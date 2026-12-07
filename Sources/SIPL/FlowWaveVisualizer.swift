import Foundation
import SwiftUI

/// Плавная «живая» волна разговора.
///
/// Несколько полупрозрачных зеркальных слоёв текут с разной скоростью и
/// складываются аддитивно: там, где они пересекаются, появляется яркое ядро,
/// а вокруг — мягкое свечение. Форму задаёт реальный спектр из PCM-отвода
/// baresip (низкие частоты в центре, высокие к краям); если спектра нет,
/// он синтезируется из общего уровня.
///
/// Вся анимация живёт в `FlowWaveMotion` (обычный класс, не `@Published`):
/// кадр ничего не инвалидирует в SwiftUI, а сглаживание считается по
/// реальному dt, поэтому движение одинаково ровное на 60 и 120 Гц.
/// Что показывает волна: живой звук разговора или ожидание без звука.
enum FlowWaveMode {
    /// Разговор: форма идёт от реального спектра.
    case live
    /// Входящий звонок: двойной «звонковый» всплеск.
    case ringing
    /// Исходящий дозвон: медленное спокойное дыхание.
    case dialing
}

struct FlowWaveVisualizer: View {
    let isMuted: Bool
    let transmitLevel: Double
    let receiveLevel: Double
    let transmitSpectrum: [Double]
    let receiveSpectrum: [Double]
    let compact: Bool
    let reduceMotion: Bool
    var mode: FlowWaveMode = .live

    @Environment(\.colorScheme) private var colorScheme
    @State private var motion = FlowWaveMotion()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                motion.advance(
                    to: time,
                    transmit: isMuted ? [] : transmitSpectrum,
                    receive: receiveSpectrum,
                    level: combinedLevel,
                    pulse: waitingPulse(at: time),
                    muted: isMuted,
                    snap: reduceMotion
                )
                draw(in: &context, size: size)
            }
        }
        .accessibilityLabel("Индикатор активности разговора")
    }

    private var combinedLevel: Double {
        let receive = min(1, max(0, receiveLevel))
        let transmit = isMuted ? 0 : min(1, max(0, transmitLevel))
        return max(receive, transmit)
    }

    /// Синтетический уровень для экранов без звука. Реальный звук (например,
    /// ранние гудки от АТС) всё равно пробивается поверх него.
    private func waitingPulse(at time: TimeInterval) -> Double {
        switch mode {
        case .live:
            return 0
        case .ringing:
            guard !reduceMotion else { return 0.45 }
            // Два коротких всплеска и пауза — ритм телефонного звонка.
            let cycle = time.truncatingRemainder(dividingBy: 1.9)
            return 0.14 + 0.62 * max(Self.burst(cycle, from: 0.0, to: 0.42), Self.burst(cycle, from: 0.50, to: 0.92))
        case .dialing:
            guard !reduceMotion else { return 0.30 }
            let breath = 0.5 + 0.5 * sin(time * 2 * .pi / 2.8)
            return 0.10 + 0.34 * breath * breath
        }
    }

    private static func burst(_ time: Double, from start: Double, to end: Double) -> Double {
        guard time > start, time < end else { return 0 }
        let wave = sin((time - start) / (end - start) * .pi)
        return wave * wave
    }

    // MARK: - Слои

    private struct Layer {
        let scale: Double       // доля максимальной высоты
        let frequency: Double   // число «горбов» основной волны
        let detail: Double      // число «горбов» второй волны
        let offset: Double
        let rgb: (Double, Double, Double)
        let opacity: Double
    }

    private static let darkLayers: [Layer] = [
        Layer(scale: 1.00, frequency: 1.6, detail: 2.9, offset: 0.0, rgb: (0.05, 0.55, 0.20), opacity: 0.60),
        Layer(scale: 0.82, frequency: 2.3, detail: 3.7, offset: 1.9, rgb: (0.55, 0.90, 0.12), opacity: 0.50),
        Layer(scale: 0.60, frequency: 3.1, detail: 4.6, offset: 3.7, rgb: (0.62, 0.95, 0.14), opacity: 0.45),
        Layer(scale: 0.22, frequency: 2.0, detail: 5.2, offset: 5.1, rgb: (0.80, 1.00, 0.55), opacity: 0.60)
    ]

    // На светлой теме аддитивное смешение выгорает в белое, поэтому слои
    // идут от светлого к тёмному и накладываются обычным образом.
    private static let lightLayers: [Layer] = [
        Layer(scale: 1.00, frequency: 1.6, detail: 2.9, offset: 0.0, rgb: (0.69, 0.94, 0.16), opacity: 0.34),
        Layer(scale: 0.82, frequency: 2.3, detail: 3.7, offset: 1.9, rgb: (0.55, 0.80, 0.08), opacity: 0.50),
        Layer(scale: 0.62, frequency: 3.1, detail: 4.6, offset: 3.7, rgb: (0.40, 0.59, 0.04), opacity: 0.72),
        Layer(scale: 0.30, frequency: 2.0, detail: 5.2, offset: 5.1, rgb: (0.26, 0.42, 0.02), opacity: 0.90)
    ]

    // MARK: - Отрисовка

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }

        let dark = colorScheme == .dark
        let layers = dark ? Self.darkLayers : Self.lightLayers
        let centerY = size.height * 0.5
        let maximumHeight = size.height * (compact ? 0.44 : 0.46)
        let samples = min(96, max(32, Int(size.width / 6)))
        let mute = motion.mute
        let energy = motion.energy

        if dark { context.blendMode = .plusLighter }

        // Центральная нить: якорь композиции и состояние «тишина».
        let railColor = color(layers[1].rgb, opacity: 0.55, mute: mute, dark: dark)
        context.fill(
            Path(CGRect(x: 0, y: centerY - 0.5, width: size.width, height: 1)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: railColor.opacity(0), location: 0),
                    .init(color: railColor, location: 0.22),
                    .init(color: railColor, location: 0.78),
                    .init(color: railColor.opacity(0), location: 1)
                ]),
                startPoint: CGPoint(x: 0, y: centerY),
                endPoint: CGPoint(x: size.width, y: centerY)
            )
        )

        var paths: [Path] = []
        paths.reserveCapacity(layers.count)
        for (index, layer) in layers.enumerated() {
            paths.append(
                envelopePath(
                    layer: layer,
                    phase: motion.phases[index],
                    samples: samples,
                    size: size,
                    centerY: centerY,
                    maximumHeight: maximumHeight
                )
            )
        }

        // Мягкий ореол — единственный размытый проход за кадр.
        let glowOpacity = (dark ? 0.50 : 0.28) * (0.25 + 0.75 * energy) * (1 - mute)
        if glowOpacity > 0.01 {
            let glowColor = color(layers[1].rgb, opacity: glowOpacity, mute: 0, dark: dark)
            let radius = max(4, maximumHeight * 0.24)
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: radius))
                glow.fill(paths[0], with: .color(glowColor))
            }
        }

        for (index, layer) in layers.enumerated() {
            let body = color(layer.rgb, opacity: layer.opacity, mute: mute, dark: dark)
            let tip = body.opacity(index == layers.count - 1 ? 0.75 : 0.38)
            context.fill(
                paths[index],
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: tip, location: 0),
                        .init(color: body, location: 0.5),
                        .init(color: tip, location: 1)
                    ]),
                    startPoint: CGPoint(x: 0, y: centerY - maximumHeight * layer.scale),
                    endPoint: CGPoint(x: 0, y: centerY + maximumHeight * layer.scale)
                )
            )
        }
    }

    private func envelopePath(
        layer: Layer,
        phase: Double,
        samples: Int,
        size: CGSize,
        centerY: CGFloat,
        maximumHeight: CGFloat
    ) -> Path {
        let bands = motion.bands
        let lastBand = Double(bands.count - 1)
        let lift = pow(motion.energy, 0.5)
        let tau = 2 * Double.pi

        var heights = [CGFloat](repeating: 0, count: samples + 1)
        for index in 1..<samples {
            let x = Double(index) / Double(samples)
            let distance = abs(x * 2 - 1)
            // Длинное заострённое схождение к краям.
            let window = pow(1 - distance * distance, 1.5)

            // Низкие частоты в центре, высокие — к краям.
            let position = distance * lastBand
            let lower = Int(position)
            let upper = min(bands.count - 1, lower + 1)
            let fraction = position - Double(lower)
            let band = bands[lower] + (bands[upper] - bands[lower]) * fraction
            let value = 0.68 * pow(band, 0.6) + 0.46 * lift

            let primary = 0.5 + 0.5 * sin(x * layer.frequency * tau + phase + layer.offset)
            let secondary = 0.5 + 0.5 * sin(x * layer.detail * tau - phase * 0.63 + layer.offset * 1.7)
            let flow = 0.6 * primary + 0.4 * secondary

            let idle = 0.014 + 0.022 * flow
            let amplitude = min(1, idle + value * (0.34 + 0.66 * flow)) * layer.scale
            heights[index] = CGFloat(amplitude * window) * maximumHeight
        }

        let step = size.width / CGFloat(samples)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: centerY))
        // Верхняя кромка слева направо, нижняя — обратно; сглаживание через
        // квадратичные кривые по серединам отрезков.
        for index in 1..<samples {
            let x = CGFloat(index) * step
            let y = centerY - heights[index]
            let nextY = centerY - heights[index + 1]
            path.addQuadCurve(
                to: CGPoint(x: x + step * 0.5, y: (y + nextY) * 0.5),
                control: CGPoint(x: x, y: y)
            )
        }
        path.addLine(to: CGPoint(x: size.width, y: centerY))
        for index in stride(from: samples - 1, through: 1, by: -1) {
            let x = CGFloat(index) * step
            let y = centerY + heights[index]
            let nextY = centerY + heights[index - 1]
            path.addQuadCurve(
                to: CGPoint(x: x - step * 0.5, y: (y + nextY) * 0.5),
                control: CGPoint(x: x, y: y)
            )
        }
        path.closeSubpath()
        return path
    }

    private func color(
        _ rgb: (Double, Double, Double),
        opacity: Double,
        mute: Double,
        dark: Bool
    ) -> Color {
        // При выключенном микрофоне волна плавно обесцвечивается.
        let gray = dark ? 0.72 : 0.42
        return Color(
            red: rgb.0 + (gray - rgb.0) * mute,
            green: rgb.1 + (gray - rgb.1) * mute,
            blue: rgb.2 + (gray - rgb.2) * mute,
            opacity: opacity * (1 - 0.55 * mute)
        )
    }
}

/// Состояние анимации волны между кадрами. Меняется только из рендера Canvas
/// на главном потоке и намеренно не наблюдается SwiftUI.
final class FlowWaveMotion {
    static let bandCount = 24

    private(set) var bands = [Double](repeating: 0, count: FlowWaveMotion.bandCount)
    private(set) var energy = 0.0
    private(set) var mute = 0.0
    private(set) var phases: [Double] = [0, 0, 0, 0]

    private var lastTime: TimeInterval?
    private static let phaseSpeeds: [Double] = [0.55, -0.80, 1.05, -0.42]

    func advance(
        to time: TimeInterval,
        transmit: [Double],
        receive: [Double],
        level: Double,
        pulse: Double,
        muted: Bool,
        snap: Bool
    ) {
        // Canvas может вызвать рендер дважды за кадр — второй вызов даст dt = 0.
        let delta = min(0.05, max(0, time - (lastTime ?? time)))
        let first = lastTime == nil
        lastTime = time
        let instant = snap || first

        // Быстрая атака и медленный спад: волна мгновенно отвечает на голос
        // и мягко оседает, без дрожания между пакетами спектра.
        let attack = instant ? 1 : 1 - exp(-delta / 0.040)
        let release = instant ? 1 : 1 - exp(-delta / 0.240)

        let clampedLevel = min(1, max(0, level))
        let count = Self.bandCount
        let hasSpectrum = !transmit.isEmpty || !receive.isEmpty
        var peak = clampedLevel
        for index in 0..<count {
            var target: Double
            if hasSpectrum {
                target = max(
                    Self.sample(transmit, at: index, of: count),
                    Self.sample(receive, at: index, of: count)
                )
            } else {
                // Нет спектра — речевой «горб» из общего уровня.
                target = clampedLevel * exp(-Double(index) / 7)
            }
            // Пульс ожидания шире речевого горба, чтобы волна дышала целиком.
            target = max(target, pulse * exp(-Double(index) / 11))
            peak = max(peak, target)
            let current = bands[index]
            bands[index] = current + (target - current) * (target > current ? attack : release)
        }

        energy += (peak - energy) * (peak > energy ? attack : release)
        let muteTarget = muted ? 1.0 : 0.0
        mute += (muteTarget - mute) * (instant ? 1 : 1 - exp(-delta / 0.18))

        // Фаза интегрируется, поэтому ускорение на громкой речи не даёт рывков.
        let speed = 1 + 2.4 * energy
        for index in phases.indices {
            phases[index] += Self.phaseSpeeds[index] * speed * delta
        }
    }

    private static func sample(_ source: [Double], at index: Int, of count: Int) -> Double {
        guard !source.isEmpty else { return 0 }
        let position = Double(index) / Double(count - 1) * Double(source.count - 1)
        let lower = Int(position)
        let upper = min(source.count - 1, lower + 1)
        let value = source[lower] + (source[upper] - source[lower]) * (position - Double(lower))
        return value.isFinite ? min(1, max(0, value)) : 0
    }
}
