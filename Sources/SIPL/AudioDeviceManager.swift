import AudioToolbox
import CoreAudio
import Foundation

struct AudioDeviceInfo: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let supportsInput: Bool
    let supportsOutput: Bool

    var stringID: String { uid }
}

@MainActor
final class AudioDeviceManager: ObservableObject {
    @Published private(set) var devices: [AudioDeviceInfo] = []
    @Published private(set) var refreshRevision = 0
    /// Устройства, которые сейчас выбраны в macOS, — для пункта «Как в системе».
    @Published private(set) var systemInputName: String?
    @Published private(set) var systemOutputName: String?

    private var outputVolumeGuardTask: Task<Void, Never>?
    private var outputVolumeGuardStopTask: Task<Void, Never>?
    private var deviceRefreshTask: Task<Void, Never>?
    private var guardedOutputVolume: Double = 0.55
    private var guardedOutputSelection = "system"
    private var guardedOutputName: String?

    var inputDevices: [AudioDeviceInfo] { devices.filter(\.supportsInput) }
    var outputDevices: [AudioDeviceInfo] { devices.filter(\.supportsOutput) }

    init() {
        refresh()
        // Подключение наушников или смена устройства в системе должны сразу
        // отражаться в панели, а не только после возврата в окно.
        for selector in [kAudioHardwarePropertyDevices,
                         kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    deinit {
        outputVolumeGuardTask?.cancel()
        outputVolumeGuardStopTask?.cancel()
        deviceRefreshTask?.cancel()
    }

    func refresh() {
        deviceRefreshTask?.cancel()
        deviceRefreshTask = nil
        refreshNow()

        // Bluetooth devices can appear a little after the first CoreAudio
        // query, especially when macOS switches headset profiles.
        deviceRefreshTask = Task { [weak self] in
            for delay in [150, 450, 900] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                self?.refreshNow()
            }
        }
    }

    private func refreshNow() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            devices = []
            refreshRevision &+= 1
            return
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(0), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            devices = []
            refreshRevision &+= 1
            return
        }
        devices = ids.compactMap { id in
            guard let name = deviceName(id), let uid = deviceUID(id) else { return nil }
            return AudioDeviceInfo(
                id: id,
                uid: uid,
                name: name,
                supportsInput: hasStreams(id, scope: kAudioObjectPropertyScopeInput),
                supportsOutput: hasStreams(id, scope: kAudioObjectPropertyScopeOutput)
            )
        }
        .filter { $0.supportsInput || $0.supportsOutput }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        systemInputName = defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice).flatMap(deviceName)
        systemOutputName = defaultOutputDeviceID().flatMap(deviceName)
        refreshRevision &+= 1
    }

    func applyOutputVolume(_ value: Double, selection: String) {
        guardedOutputVolume = min(max(value, 0), 1)
        guardedOutputSelection = selection
        guardedOutputName = preferredOutputName(for: selection) ?? guardedOutputName
        enforceGuardedOutputVolume()
    }

    func beginOutputVolumeGuard(value: Double, selection: String) {
        outputVolumeGuardStopTask?.cancel()
        outputVolumeGuardStopTask = nil
        outputVolumeGuardTask?.cancel()

        guardedOutputVolume = min(max(value, 0), 1)
        guardedOutputSelection = selection
        guardedOutputName = preferredOutputName(for: selection)
        enforceGuardedOutputVolume()

        outputVolumeGuardTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.enforceGuardedOutputVolume()
                attempt += 1
                let delay = attempt <= 80 ? 100 : 500
                try? await Task.sleep(for: .milliseconds(delay))
            }
        }
    }

    func endOutputVolumeGuard() {
        outputVolumeGuardStopTask?.cancel()
        outputVolumeGuardStopTask = Task { [weak self] in
            // Bluetooth switches back from the headset profile after the call
            // closes, so keep restoring the selected level during that switch.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.enforceGuardedOutputVolume()
            self.outputVolumeGuardTask?.cancel()
            self.outputVolumeGuardTask = nil
            self.outputVolumeGuardStopTask = nil
        }
    }

    func stopOutputVolumeGuard() {
        outputVolumeGuardTask?.cancel()
        outputVolumeGuardTask = nil
        outputVolumeGuardStopTask?.cancel()
        outputVolumeGuardStopTask = nil
    }

    private func enforceGuardedOutputVolume() {
        let volume = Float32(guardedOutputVolume)
        for deviceID in targetOutputDeviceIDs(
            selection: guardedOutputSelection,
            preferredName: guardedOutputName
        ) {
            _ = setOutputVolume(volume, deviceID: deviceID)
        }
    }

    private func targetOutputDeviceIDs(selection: String, preferredName: String?) -> [AudioDeviceID] {
        let allIDs = allAudioDeviceIDs()
        var result = Set<AudioDeviceID>()
        let defaultID = defaultOutputDeviceID()

        if selection == "system", let defaultID {
            result.insert(defaultID)
        }

        for id in allIDs where hasStreams(id, scope: kAudioObjectPropertyScopeOutput) {
            let uid = deviceUID(id)
            let name = deviceName(id)
            let selectedDirectly = selection != "system" && (uid == selection || String(id) == selection)
            let selectedByName = namesMatch(name, preferredName)
            let activeBluetooth = isBluetoothDevice(id) && isDeviceRunning(id)

            if selectedDirectly || selectedByName || activeBluetooth {
                result.insert(id)
            }
        }

        if result.isEmpty, let defaultID {
            result.insert(defaultID)
        }
        return Array(result)
    }

    private func preferredOutputName(for selection: String) -> String? {
        if selection == "system", let defaultID = defaultOutputDeviceID() {
            return deviceName(defaultID)
        }

        return devices.first {
            $0.uid == selection || String($0.id) == selection || $0.name == selection
        }?.name
    }

    private func namesMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs, !lhs.isEmpty, !rhs.isEmpty else { return false }
        let left = lhs.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let right = rhs.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return left == right || left.contains(right) || right.contains(left)
    }

    private func setOutputVolume(_ value: Float32, deviceID: AudioDeviceID) -> Bool {
        if setScalarProperty(
            value,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            deviceID: deviceID,
            element: kAudioObjectPropertyElementMain
        ) {
            return true
        }

        var changed = false
        for element in [
            kAudioObjectPropertyElementMain,
            AudioObjectPropertyElement(1),
            AudioObjectPropertyElement(2)
        ] {
            changed = setScalarProperty(
                value,
                selector: kAudioDevicePropertyVolumeScalar,
                deviceID: deviceID,
                element: element
            ) || changed
        }
        return changed
    }

    private func setScalarProperty(
        _ requestedValue: Float32,
        selector: AudioObjectPropertySelector,
        deviceID: AudioDeviceID,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }

        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr,
              settable.boolValue else { return false }

        var currentValue = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &currentValue) == noErr,
           abs(currentValue - requestedValue) < 0.005 {
            return true
        }

        var value = requestedValue
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &value
        ) == noErr
    }

    private func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr else { return [] }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(0), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &ids
        ) == noErr else { return [] }
        return ids
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        defaultDeviceID(kAudioHardwarePropertyDefaultOutputDevice)
    }

    private func defaultDeviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr else { return nil }
        return deviceID
    }

    private func isBluetoothDevice(_ id: AudioDeviceID) -> Bool {
        guard let transport = uint32Property(id, selector: kAudioDevicePropertyTransportType) else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private func isDeviceRunning(_ id: AudioDeviceID) -> Bool {
        uint32Property(id, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
    }

    private func uint32Property(_ id: AudioDeviceID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func deviceUID(_ id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &uid) == noErr,
              let uid else { return nil }
        return uid.takeUnretainedValue() as String
    }

    private func deviceName(_ id: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
              let name else { return nil }
        return name.takeUnretainedValue() as String
    }

    private func hasStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }
}
