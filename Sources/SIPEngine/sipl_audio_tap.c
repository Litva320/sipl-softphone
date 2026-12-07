/*
 * SIPL audio spectrum tap for baresip 4.x.
 *
 * The filter observes decoded/encoded PCM frames without changing them.  It
 * keeps a small mono ring buffer, runs a 24-band Goertzel analysis, and sends
 * quantised band values to SIPL over localhost UDP.  The audio callback never
 * allocates or waits on a lock; the datagram is small and non-blocking.
 */

#include <re.h>
#include <re/rem_au.h>
#include <re/rem_aulevel.h>
#include <re/rem_auframe.h>
#include <baresip.h>

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <netinet/in.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define SIPL_METER_NAME "sipl_audio_tap"
#define SIPL_METER_PORT 54445
#define SIPL_BANDS 24
/* 1024 samples keeps speech onset responsive even for an 8 kHz G.711 call
 * (~128 ms analysis window) while retaining enough frequency resolution for
 * the 24 visual bands. */
#define SIPL_FFT_SIZE 1024

struct sipl_meter_core {
	uint32_t srate;
	uint8_t ch;
	enum aufmt fmt;
	float ring[SIPL_FFT_SIZE];
	float window[SIPL_FFT_SIZE];
	size_t write;
	size_t count;
	bool window_ready;
	bool tx;
};

/* These base structs deliberately stay first: baresip owns the filter state
 * and can release it with its normal mem_* lifecycle. */
struct sipl_meter_enc {
	struct aufilt_enc_st st;
	struct sipl_meter_core core;
};

struct sipl_meter_dec {
	struct aufilt_dec_st st;
	struct sipl_meter_core core;
};

static int meter_socket = -1;
static struct sockaddr_in meter_destination;
static float input_gain = 1.0f;
static float output_gain = 1.0f;

static float bounded_gain(double value)
{
	if (!isfinite(value))
		return 1.0f;
	if (value < 0.0)
		return 0.0f;
	if (value > 1.0)
		return 1.0f;
	return (float)value;
}

static void load_gains(void)
{
	struct conf *conf = conf_cur();
	double value;

	if (!conf)
		return;

	if (conf_get_float(conf, "sipl_audio_input_gain", &value) == 0)
		input_gain = bounded_gain(value);
	if (conf_get_float(conf, "sipl_audio_output_gain", &value) == 0)
		output_gain = bounded_gain(value);
}

static void apply_gain(struct auframe *af, float gain)
{
	size_t i;

	if (!af || !af->sampv || gain >= 0.9999f)
		return;

	switch (af->fmt) {
	case AUFMT_S16LE: {
		int16_t *samples = (int16_t *)af->sampv;
		for (i = 0; i < af->sampc; ++i) {
			long value = lrintf((float)samples[i] * gain);
			if (value > INT16_MAX)
				value = INT16_MAX;
			else if (value < INT16_MIN)
				value = INT16_MIN;
			samples[i] = (int16_t)value;
		}
		break;
	}
	case AUFMT_S32LE: {
		int32_t *samples = (int32_t *)af->sampv;
		for (i = 0; i < af->sampc; ++i) {
			long long value = llrint((double)samples[i] * gain);
			if (value > INT32_MAX)
				value = INT32_MAX;
			else if (value < INT32_MIN)
				value = INT32_MIN;
			samples[i] = (int32_t)value;
		}
		break;
	}
	case AUFMT_FLOAT: {
		float *samples = (float *)af->sampv;
		for (i = 0; i < af->sampc; ++i)
			samples[i] *= gain;
		break;
	}
	default:
		break;
	}
}

static float sample_at(const struct auframe *af, size_t index)
{
	if (!af || !af->sampv || index >= af->sampc)
		return 0.0f;

	switch (af->fmt) {
	case AUFMT_S16LE:
		return (float)((const int16_t *)af->sampv)[index] / 32768.0f;
	case AUFMT_S32LE:
		return (float)((const int32_t *)af->sampv)[index] / 2147483648.0f;
	case AUFMT_FLOAT:
		return ((const float *)af->sampv)[index];
	default:
		return 0.0f;
	}
}

static void core_reset(struct sipl_meter_core *core,
		       const struct aufilt_prm *prm, bool tx)
{
	if (!core || !prm)
		return;

	core->srate = prm->srate;
	core->ch = prm->ch ? prm->ch : 1;
	core->fmt = (enum aufmt)prm->fmt;
	core->write = 0;
	core->count = 0;
	core->window_ready = false;
	core->tx = tx;
}

static void ensure_window(struct sipl_meter_core *core)
{
	size_t i;

	if (!core || core->window_ready)
		return;

	for (i = 0; i < SIPL_FFT_SIZE; ++i) {
		const double phase = (2.0 * M_PI * (double)i)
			/ (double)(SIPL_FFT_SIZE - 1);
		core->window[i] = (float)(0.5 - 0.5 * cos(phase));
	}
	core->window_ready = true;
}

static double band_frequency(const struct sipl_meter_core *core, int band)
{
	const double low = 85.0;
	const double high = fmax(low + 1.0,
				fmin((double)core->srate * 0.44, 12000.0));
	const double position = (double)band / (double)(SIPL_BANDS - 1);

	return low * pow(high / low, position);
}

static double goertzel_power(const struct sipl_meter_core *core, int bin)
{
	double previous = 0.0;
	double previous2 = 0.0;
	const double omega = 2.0 * M_PI * (double)bin
		/ (double)SIPL_FFT_SIZE;
	const double coefficient = 2.0 * cos(omega);
	size_t i;

	/* core->write points to the oldest sample once the ring is full. */
	for (i = 0; i < SIPL_FFT_SIZE; ++i) {
		const size_t index = (core->write + i) % SIPL_FFT_SIZE;
		const double sample = (double)core->ring[index]
			* (double)core->window[i];
		const double current = sample + coefficient * previous - previous2;
		previous2 = previous;
		previous = current;
	}

	return fmax(0.0, previous2 * previous2 + previous * previous
			- coefficient * previous * previous2);
}

static void send_bands(const struct sipl_meter_core *core)
{
	uint8_t packet[8 + SIPL_BANDS * 2];
	int band;

	if (!core || meter_socket < 0 || core->srate == 0)
		return;

	packet[0] = 'S';
	packet[1] = 'P';
	packet[2] = 'L';
	packet[3] = 'V';
	packet[4] = 1; /* protocol version */
	packet[5] = core->tx ? 1 : 0;
	packet[6] = SIPL_BANDS;
	packet[7] = 0;

	for (band = 0; band < SIPL_BANDS; ++band) {
		const double frequency = band_frequency(core, band);
		int bin = (int)lround(frequency * (double)SIPL_FFT_SIZE
				     / (double)core->srate);
		double magnitude;
		double value;
		uint16_t quantised;

		bin = bin < 1 ? 1 : bin;
		bin = bin > SIPL_FFT_SIZE / 2 - 1
			? SIPL_FFT_SIZE / 2 - 1 : bin;
		magnitude = 2.0 * sqrt(goertzel_power(core, bin))
			/ (double)SIPL_FFT_SIZE;

		/* Square-root compression makes quiet speech visible while the
		 * top end still has room for loud consonants. */
		value = sqrt(fmax(0.0, magnitude)) * 2.15;
		value = (value - 0.055) * 1.18;
		value = value < 0.0 ? 0.0 : value > 1.0 ? 1.0 : value;
		quantised = (uint16_t)lround(value * 65535.0);
		packet[8 + band * 2] = (uint8_t)(quantised & 0xff);
		packet[9 + band * 2] = (uint8_t)(quantised >> 8);
	}

	(void)sendto(meter_socket, packet, sizeof(packet), MSG_DONTWAIT,
		     (const struct sockaddr *)&meter_destination,
		     sizeof(meter_destination));
}

static void consume_frame(struct sipl_meter_core *core,
			   const struct auframe *af)
{
	size_t frame_samples;
	size_t frame;

	if (!core || !af || !af->sampv || !af->sampc)
		return;

	core->srate = af->srate ? af->srate : core->srate;
	core->ch = af->ch ? af->ch : core->ch;
	core->fmt = af->fmt;
	ensure_window(core);
	frame_samples = af->sampc / (core->ch ? core->ch : 1);

	for (frame = 0; frame < frame_samples; ++frame) {
		double mono = 0.0;
		uint8_t channel;

		for (channel = 0; channel < core->ch; ++channel)
			mono += sample_at(af, frame * core->ch + channel);
		mono /= (double)core->ch;

		core->ring[core->write] = (float)mono;
		core->write = (core->write + 1) % SIPL_FFT_SIZE;
		if (core->count < SIPL_FFT_SIZE)
			++core->count;
	}

	if (core->count == SIPL_FFT_SIZE)
		send_bands(core);
}

static int enc_update(struct aufilt_enc_st **stp, void **ctx,
		      const struct aufilt *af, struct aufilt_prm *prm,
		      const struct audio *au)
{
	struct sipl_meter_enc *meter;

	(void)au;
	if (!stp || !prm)
		return EINVAL;

	if (*stp) {
		meter = (struct sipl_meter_enc *)*stp;
		core_reset(&meter->core, prm, true);
		return 0;
	}

	meter = mem_zalloc(sizeof(*meter), NULL);
	if (!meter)
		return ENOMEM;
	meter->st.af = af;
	core_reset(&meter->core, prm, true);
	*stp = &meter->st;
	if (ctx)
		*ctx = NULL;
	return 0;
}

static int dec_update(struct aufilt_dec_st **stp, void **ctx,
		      const struct aufilt *af, struct aufilt_prm *prm,
		      const struct audio *au)
{
	struct sipl_meter_dec *meter;

	(void)au;
	if (!stp || !prm)
		return EINVAL;

	if (*stp) {
		meter = (struct sipl_meter_dec *)*stp;
		core_reset(&meter->core, prm, false);
		return 0;
	}

	meter = mem_zalloc(sizeof(*meter), NULL);
	if (!meter)
		return ENOMEM;
	meter->st.af = af;
	core_reset(&meter->core, prm, false);
	*stp = &meter->st;
	if (ctx)
		*ctx = NULL;
	return 0;
}

static int encode_frame(struct aufilt_enc_st *st, struct auframe *af)
{
	struct sipl_meter_enc *meter = (struct sipl_meter_enc *)st;
	apply_gain(af, input_gain);
	consume_frame(&meter->core, af);
	return 0;
}

static int decode_frame(struct aufilt_dec_st *st, struct auframe *af)
{
	struct sipl_meter_dec *meter = (struct sipl_meter_dec *)st;
	apply_gain(af, output_gain);
	consume_frame(&meter->core, af);
	return 0;
}

static struct aufilt meter_filter = {
	.name = SIPL_METER_NAME,
	.enabled = true,
	.encupdh = enc_update,
	.ench = encode_frame,
	.decupdh = dec_update,
	.dech = decode_frame,
};

static int module_init(void)
{
	struct sockaddr_in destination;
	int flags;

	load_gains();

	meter_socket = socket(AF_INET, SOCK_DGRAM, 0);
	if (meter_socket < 0)
		return errno;

	flags = fcntl(meter_socket, F_GETFL, 0);
	if (flags >= 0)
		(void)fcntl(meter_socket, F_SETFL, flags | O_NONBLOCK);

	memset(&destination, 0, sizeof(destination));
	destination.sin_family = AF_INET;
	destination.sin_port = htons(SIPL_METER_PORT);
	(void)inet_pton(AF_INET, "127.0.0.1", &destination.sin_addr);
	meter_destination = destination;

	aufilt_register(baresip_aufiltl(), &meter_filter);
	return 0;
}

static int module_close(void)
{
	aufilt_unregister(&meter_filter);
	if (meter_socket >= 0) {
		close(meter_socket);
		meter_socket = -1;
	}
	return 0;
}

EXPORT_SYM const struct mod_export DECL_EXPORTS(sipl_audio_tap) = {
	.name = SIPL_METER_NAME,
	.type = "aufilt",
	.init = module_init,
	.close = module_close,
};
