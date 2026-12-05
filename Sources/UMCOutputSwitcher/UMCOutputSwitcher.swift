import AppKit
import Carbon
import CoreAudio

enum AudioError: LocalizedError {
    case deviceUnavailable
    case propertyUnsupported
    case propertyReadOnly
    case invalidMapping(UInt32)
    case osStatus(OSStatus, String)
    case verificationFailed([UInt32])
    case layoutVerificationFailed
    case restoreFailed(String)

    var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "The selected interface is unavailable. Check Output Settings."
        case .propertyUnsupported:
            return "This driver does not expose the preferred stereo channels setting."
        case .propertyReadOnly:
            return "The preferred stereo channels setting is read-only."
        case .invalidMapping(let count):
            return "Review both presets in Output Settings. This interface has \(count) outputs."
        case .osStatus(let status, let operation):
            return "\(operation) failed (Core Audio error \(status))."
        case .verificationFailed(let channels):
            return "The driver did not keep the requested setting. It read back \(channels.map(String.init).joined(separator: "/"))."
        case .layoutVerificationFailed:
            return "The speaker layout did not match the requested stereo pair."
        case .restoreFailed(let reason):
            return "\(reason) The previous routing could not be restored. Check Audio MIDI Setup."
        }
    }
}

final class AudioDeviceController {
    let preferences: OutputPreferences
    private(set) var devices: [OutputDevice] = []
    private(set) var device: OutputDevice?
    var deviceID: AudioDeviceID? { device?.id }
    var deviceName: String? { device?.name }
    var mapping: OutputMapping { device.map { preferences.mapping(for: $0.uid) } ?? .standard }
    var canSwitch: Bool { device.map { mapping.isValid(for: $0.channelCount) } ?? false }
    private var deviceListenerID: AudioDeviceID?
    var onChange: (() -> Void)?

    private let propertyQueue = DispatchQueue.main
    private lazy var hardwareListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.rescan()
    }
    private lazy var stereoListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.onChange?()
    }

    init(preferences: OutputPreferences = OutputPreferences()) {
        self.preferences = preferences
        var address = Self.hardwareDevicesAddress
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            propertyQueue,
            hardwareListener
        )
        rescan()
    }

    deinit {
        var hardwareAddress = Self.hardwareDevicesAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &hardwareAddress,
            propertyQueue,
            hardwareListener
        )
        removeDeviceListener()
    }

    func rescan() {
        let previous = deviceID
        devices = Self.allDeviceIDs().compactMap { id in
            guard Self.isSettable(id, Self.stereoAddress), Self.isSettable(id, Self.layoutAddress),
                  let count = try? outputChannelCount(id: id), count >= 3,
                  let name = Self.stringProperty(id: id, selector: kAudioObjectPropertyName),
                  let uid = Self.stringProperty(id: id, selector: kAudioDevicePropertyDeviceUID) else { return nil }
            return OutputDevice(id: id, uid: uid, name: name, channelCount: count)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if let uid = preferences.selectedDeviceUID {
            device = devices.first { $0.uid == uid }
        } else {
            device = devices.first { $0.name.localizedCaseInsensitiveContains("UMC404HD") }
        }
        if previous != deviceID {
            removeDeviceListener(id: previous)
            installDeviceListener()
        }
        onChange?()
    }

    func currentPair() throws -> StereoPair? {
        guard let id = deviceID else { throw AudioError.deviceUnavailable }
        let channels = try readPreferredChannels(id: id)
        let currentMapping = mapping
        let preset = StereoPair.allCases.first { currentMapping[$0].channels == channels }
        guard let preset, try layoutMatches(currentMapping[preset], id: id) else { return nil }
        return preset
    }

    func currentChannels() throws -> [UInt32] {
        guard let id = deviceID else { throw AudioError.deviceUnavailable }
        return try readPreferredChannels(id: id)
    }

    func set(_ preset: StereoPair) throws {
        guard let id = deviceID else { throw AudioError.deviceUnavailable }
        var address = Self.stereoAddress
        guard AudioObjectHasProperty(id, &address) else { throw AudioError.propertyUnsupported }

        var settable = DarwinBoolean(false)
        let settableStatus = AudioObjectIsPropertySettable(id, &address, &settable)
        guard settableStatus == noErr else { throw AudioError.osStatus(settableStatus, "Checking the setting") }
        guard settable.boolValue else { throw AudioError.propertyReadOnly }

        let channelCount = try outputChannelCount(id: id)
        let currentMapping = mapping
        guard currentMapping.isValid(for: channelCount) else { throw AudioError.invalidMapping(channelCount) }
        let pair = currentMapping[preset]

        var layoutAddress = Self.layoutAddress
        let layoutStatus = AudioObjectIsPropertySettable(id, &layoutAddress, &settable)
        guard layoutStatus == noErr else { throw AudioError.osStatus(layoutStatus, "Checking the speaker layout") }
        guard settable.boolValue else { throw AudioError.osStatus(kAudioHardwareIllegalOperationError, "Writing the read-only speaker layout") }

        let previousChannels = try readPreferredChannels(id: id)
        let previousLayout = try readLayout(id: id)
        let newLayout = Self.makeLayout(pair, channelCount: channelCount)
        try writeChannels(pair.channels, id: id)
        do {
            try writeLayout(newLayout, id: id)
            let readback = try readPreferredChannels(id: id)
            guard readback == pair.channels else { throw AudioError.verificationFailed(readback) }
            guard try layoutMatches(pair, id: id) else { throw AudioError.layoutVerificationFailed }
        } catch {
            let restoredChannels = (try? writeChannels(previousChannels, id: id)) != nil
            let restoredLayout = (try? writeLayout(previousLayout, id: id)) != nil
            guard restoredChannels, restoredLayout else { throw AudioError.restoreFailed(error.localizedDescription) }
            throw error
        }
        onChange?()
    }

    private func writeChannels(_ channels: [UInt32], id: AudioDeviceID) throws {
        var address = Self.stereoAddress
        let status = channels.withUnsafeBytes { bytes in
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(bytes.count), bytes.baseAddress!)
        }
        guard status == noErr else { throw AudioError.osStatus(status, "Changing preferred channels") }
    }

    // Audio MIDI Setup writes a per-output description with left/right speaker labels
    // and leaves the other physical outputs unused.
    private static let layoutHeaderSize = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
    private static let descriptionSize = MemoryLayout<AudioChannelDescription>.stride

    private static func makeLayout(_ pair: ChannelPair, channelCount: UInt32) -> Data {
        let header: [UInt32] = [kAudioChannelLayoutTag_UseChannelDescriptions, 0, channelCount]
        var layout = header.withUnsafeBytes { Data($0) }
        for channel in 1...channelCount {
            var description = AudioChannelDescription(
                mChannelLabel: kAudioChannelLabel_Unknown, mChannelFlags: [], mCoordinates: (0, 0, 0)
            )
            if channel == pair.left || channel == pair.right {
                let isLeft = channel == pair.left
                description.mChannelLabel = isLeft ? kAudioChannelLabel_Left : kAudioChannelLabel_Right
                description.mChannelFlags = .sphericalCoordinates
                description.mCoordinates = (isLeft ? -30 : 30, 0, 1)
            }
            withUnsafeBytes(of: &description) { layout.append(contentsOf: $0) }
        }
        return layout
    }

    private func readLayout(id: AudioDeviceID) throws -> Data {
        var address = Self.layoutAddress
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size)
        guard status == noErr, size > 0 else { throw AudioError.osStatus(status, "Reading the speaker layout") }
        var layout = Data(count: Int(size))
        status = layout.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { throw AudioError.osStatus(status, "Reading the speaker layout") }
        return layout.prefix(Int(size))
    }

    private func writeLayout(_ layout: Data, id: AudioDeviceID) throws {
        var address = Self.layoutAddress
        let status = layout.withUnsafeBytes { bytes in
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(bytes.count), bytes.baseAddress!)
        }
        guard status == noErr else { throw AudioError.osStatus(status, "Changing the speaker layout") }
    }

    private func layoutMatches(_ pair: ChannelPair, id: AudioDeviceID) throws -> Bool {
        let layout = try readLayout(id: id)
        return layout.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.count >= Self.layoutHeaderSize,
                  bytes.loadUnaligned(as: UInt32.self) == kAudioChannelLayoutTag_UseChannelDescriptions else { return false }
            let count = Int(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            guard count >= Int(max(pair.left, pair.right)),
                  count <= (bytes.count - Self.layoutHeaderSize) / Self.descriptionSize else { return false }
            for index in 0..<count {
                let label = bytes.loadUnaligned(fromByteOffset: Self.layoutHeaderSize + index * Self.descriptionSize, as: UInt32.self)
                let channel = UInt32(index + 1)
                switch channel {
                case pair.left:
                    guard label == kAudioChannelLabel_Left else { return false }
                case pair.right:
                    guard label == kAudioChannelLabel_Right else { return false }
                default:
                    guard label == kAudioChannelLabel_Unknown || label == kAudioChannelLabel_Unused else { return false }
                }
            }
            return true
        }
    }

    private func readPreferredChannels(id: AudioDeviceID) throws -> [UInt32] {
        var address = Self.stereoAddress
        guard AudioObjectHasProperty(id, &address) else { throw AudioError.propertyUnsupported }
        var channels = [UInt32](repeating: 0, count: 2)
        var size = UInt32(MemoryLayout<UInt32>.size * channels.count)
        let status = channels.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { throw AudioError.osStatus(status, "Reading preferred channels") }
        return channels
    }

    private func outputChannelCount(id: AudioDeviceID) throws -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size)
        guard status == noErr else { throw AudioError.osStatus(status, "Reading output configuration") }
        guard size >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw)
        guard status == noErr else { throw AudioError.osStatus(status, "Reading output configuration") }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + $1.mNumberChannels }
    }

    private func installDeviceListener() {
        guard let id = deviceID else { return }
        var address = Self.stereoAddress
        guard AudioObjectHasProperty(id, &address) else { return }
        let status = AudioObjectAddPropertyListenerBlock(id, &address, propertyQueue, stereoListener)
        var layout = Self.layoutAddress
        let layoutStatus = AudioObjectAddPropertyListenerBlock(id, &layout, propertyQueue, stereoListener)
        if status == noErr || layoutStatus == noErr { deviceListenerID = id }
    }

    private func removeDeviceListener(id: AudioDeviceID? = nil) {
        guard let listenerID = id ?? deviceListenerID else { return }
        var address = Self.stereoAddress
        AudioObjectRemovePropertyListenerBlock(listenerID, &address, propertyQueue, stereoListener)
        var layout = Self.layoutAddress
        AudioObjectRemovePropertyListenerBlock(listenerID, &layout, propertyQueue, stereoListener)
        deviceListenerID = nil
    }

    private static let hardwareDevicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private static let stereoAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyPreferredChannelsForStereo,
        mScope: kAudioObjectPropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static let layoutAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyPreferredChannelLayout,
        mScope: kAudioObjectPropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = hardwareDevicesAddress
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioDeviceID>.size else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? Array(ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size)) : []
    }

    private static func isSettable(_ id: AudioDeviceID, _ property: AudioObjectPropertyAddress) -> Bool {
        var address = property
        var settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &address, &settable) == noErr && settable.boolValue
    }

    private static func stringProperty(id: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        }
        return status == noErr ? value as String : nil
    }
}

private final class HotKeyController {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    var onPress: (() -> Void)?

    init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            if hotKeyID.id == 1 {
                Unmanaged<HotKeyController>.fromOpaque(userData).takeUnretainedValue().onPress?()
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    deinit {
        disable()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    func setEnabled(_ enabled: Bool) -> Bool {
        disable()
        guard enabled else { return true }
        let id = EventHotKeyID(signature: OSType(0x554D4334), id: 1) // "UMC4"
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_U), UInt32(cmdKey | optionKey | controlKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
        return status == noErr
    }

    private func disable() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let audio = AudioDeviceController()
    private let hotKey = HotKeyController()
    private var statusItem: NSStatusItem!
    private let shortcutDefaultsKey = "globalShortcutEnabled"
    private var lastError: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "hifispeaker.2", accessibilityDescription: "UMC output")
        statusItem.button?.imagePosition = .imageOnly

        audio.onChange = { [weak self] in self?.refreshMenu() }
        hotKey.onPress = { [weak self] in self?.toggleOutput() }

        UserDefaults.standard.register(defaults: [shortcutDefaultsKey: true])
        let shortcutEnabled = UserDefaults.standard.bool(forKey: shortcutDefaultsKey)
        if !hotKey.setEnabled(shortcutEnabled) {
            UserDefaults.standard.set(false, forKey: shortcutDefaultsKey)
            lastError = "⌃⌥⌘U is already used by another app."
        }
        refreshMenu()
    }

    private func refreshMenu() {
        guard statusItem != nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let deviceTitle = audio.deviceName.map { "Device: \($0)" } ?? "No interface selected or connected"
        let deviceItem = NSMenuItem(title: deviceTitle, action: nil, keyEquivalent: "")
        deviceItem.isEnabled = false
        menu.addItem(deviceItem)
        menu.addItem(.separator())

        var selected: StereoPair?
        var rawChannels: [UInt32]?
        do {
            selected = try audio.currentPair()
            rawChannels = try audio.currentChannels()
        } catch {
            selected = nil
            rawChannels = nil
            if audio.deviceID != nil { lastError = error.localizedDescription }
        }

        menu.addItem(pairItem(.headphones, selected: selected))
        menu.addItem(pairItem(.speakers, selected: selected))
        if audio.deviceID != nil, !audio.canSwitch {
            menu.addItem(withTitle: "Assign both presets in Output Settings", action: nil, keyEquivalent: "")
        } else if let rawChannels, selected == nil {
            let current = NSMenuItem(title: "Stereo \(rawChannels.map(String.init).joined(separator: "/")) · Choose a pair to apply its layout", action: nil, keyEquivalent: "")
            current.isEnabled = false
            menu.addItem(current)
        }

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Output Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let shortcut = NSMenuItem(title: "Global Shortcut: ⌃⌥⌘U", action: #selector(toggleShortcut(_:)), keyEquivalent: "")
        shortcut.target = self
        shortcut.state = UserDefaults.standard.bool(forKey: shortcutDefaultsKey) ? .on : .off
        menu.addItem(shortcut)

        let rescan = NSMenuItem(title: "Rescan Audio Devices", action: #selector(rescan), keyEquivalent: "r")
        rescan.target = self
        menu.addItem(rescan)

        if let lastError {
            menu.addItem(.separator())
            let errorItem = NSMenuItem(title: "⚠ \(lastError)", action: nil, keyEquivalent: "")
            errorItem.isEnabled = false
            menu.addItem(errorItem)
        }

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit UMC Output Switcher", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu

        if let selected {
            let title = title(for: selected)
            statusItem.button?.toolTip = title
            statusItem.button?.image = NSImage(systemSymbolName: selected == .headphones ? "headphones" : "hifispeaker.2", accessibilityDescription: title)
        } else {
            statusItem.button?.toolTip = deviceTitle
            statusItem.button?.image = NSImage(systemSymbolName: audio.deviceID == nil ? "hifispeaker.slash" : "hifispeaker.2", accessibilityDescription: deviceTitle)
        }
    }

    private func pairItem(_ pair: StereoPair, selected: StereoPair?) -> NSMenuItem {
        let item = NSMenuItem(title: title(for: pair), action: #selector(selectPair(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = pair == .headphones ? 0 : 1
        item.state = selected == pair ? .on : .off
        item.isEnabled = audio.canSwitch
        return item
    }

    private func title(for preset: StereoPair) -> String {
        "\(preset.name) (\(audio.mapping[preset].label))"
    }

    @objc private func openSettings() {
        audio.rescan()
        NSApp.activate(ignoringOtherApps: true)
        guard !audio.devices.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "No compatible interface found"
            alert.informativeText = "Connect an interface with at least three output channels and editable speaker routing in Audio MIDI Setup."
            alert.runModal()
            return
        }

        let form = OutputSettingsForm(devices: audio.devices, selectedUID: audio.device?.uid, preferences: audio.preferences)
        guard form.alert.runModal() == .alertFirstButtonReturn, let (device, mapping) = form.selection else { return }
        audio.rescan()
        guard let connected = audio.devices.first(where: { $0.uid == device.uid }),
              mapping.isValid(for: connected.channelCount) else {
            report(AudioError.deviceUnavailable)
            return
        }
        do {
            try audio.preferences.save(mapping, for: device.uid)
            lastError = nil
            audio.rescan()
        } catch {
            report(error)
        }
    }

    @objc private func selectPair(_ sender: NSMenuItem) {
        setPair(sender.representedObject as? Int == 0 ? .headphones : .speakers)
    }

    private func toggleOutput() {
        do {
            let next: StereoPair = try audio.currentPair() == .headphones ? .speakers : .headphones
            setPair(next)
        } catch {
            report(error)
        }
    }

    private func setPair(_ pair: StereoPair) {
        do {
            try audio.set(pair)
            lastError = nil
        } catch {
            report(error)
        }
        refreshMenu()
    }

    private func report(_ error: Error) {
        lastError = error.localizedDescription
        NSSound.beep()
        refreshMenu()
    }

    @objc private func toggleShortcut(_ sender: NSMenuItem) {
        let enable = sender.state != .on
        let accepted = hotKey.setEnabled(enable)
        UserDefaults.standard.set(enable && accepted, forKey: shortcutDefaultsKey)
        lastError = accepted ? nil : "⌃⌥⌘U is already used by another app."
        refreshMenu()
    }

    @objc private func rescan() {
        lastError = nil
        audio.rescan()
    }
}
