import AppKit

struct ChannelPair: Codable, Equatable {
    let left: UInt32
    let right: UInt32

    var channels: [UInt32] { [left, right] }
    var label: String { "\(left)/\(right)" }

    func isValid(for outputCount: UInt32) -> Bool {
        left > 0 && right > 0 && left != right && max(left, right) <= outputCount
    }
}

enum StereoPair: CaseIterable {
    case headphones, speakers

    var name: String { self == .headphones ? "Headphones" : "Speakers" }
}

struct OutputMapping: Codable {
    let headphones: ChannelPair
    let speakers: ChannelPair

    static let standard = OutputMapping(
        headphones: ChannelPair(left: 1, right: 2),
        speakers: ChannelPair(left: 3, right: 4)
    )

    subscript(preset: StereoPair) -> ChannelPair {
        preset == .headphones ? headphones : speakers
    }

    func isValid(for outputCount: UInt32) -> Bool {
        headphones != speakers && headphones.isValid(for: outputCount) && speakers.isValid(for: outputCount)
    }
}

struct OutputDevice {
    let id: UInt32
    let uid: String
    let name: String
    let channelCount: UInt32
}

struct OutputPreferences {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var selectedDeviceUID: String? { defaults.string(forKey: "outputDeviceUID") }

    func mapping(for uid: String) -> OutputMapping {
        guard let data = defaults.data(forKey: "outputMapping." + uid),
              let mapping = try? JSONDecoder().decode(OutputMapping.self, from: data) else { return .standard }
        return mapping
    }

    func save(_ mapping: OutputMapping, for uid: String) throws {
        let data = try JSONEncoder().encode(mapping)
        defaults.set(data, forKey: "outputMapping." + uid)
        defaults.set(uid, forKey: "outputDeviceUID")
    }
}

final class OutputSettingsForm: NSObject {
    private let devices: [OutputDevice]
    private let preferences: OutputPreferences
    private let devicePicker = NSPopUpButton()
    private let channelPickers = (0..<4).map { _ in NSPopUpButton() }
    private let feedback = NSTextField(labelWithString: "")
    private let saveButton: NSButton
    private var drafts: [String: OutputMapping] = [:]
    private var displayedDevice: OutputDevice?
    let alert = NSAlert()

    init(devices: [OutputDevice], selectedUID: String?, preferences: OutputPreferences) {
        self.devices = devices
        self.preferences = preferences
        saveButton = alert.addButton(withTitle: "Save")
        super.init()
        alert.addButton(withTitle: "Cancel")
        alert.messageText = "Output Settings"
        alert.informativeText = "Choose an interface and assign the left and right channels for each preset."

        for device in devices {
            devicePicker.menu?.addItem(withTitle: "\(device.name) (\(device.channelCount) outputs)", action: nil, keyEquivalent: "")
        }
        devicePicker.selectItem(at: devices.firstIndex { $0.uid == selectedUID } ?? 0)
        devicePicker.setAccessibilityLabel("Audio interface")
        devicePicker.target = self
        devicePicker.action = #selector(deviceChanged)

        for (index, picker) in channelPickers.enumerated() {
            picker.target = self
            picker.action = #selector(updateValidation)
            picker.setAccessibilityLabel("\(index < 2 ? "Headphones" : "Speakers") \(index.isMultiple(of: 2) ? "left" : "right") channel")
        }
        let channels = NSGridView(views: [
            [NSGridCell.emptyContentView, NSTextField(labelWithString: "Left"), NSTextField(labelWithString: "Right")],
            [NSTextField(labelWithString: "Headphones"), channelPickers[0], channelPickers[1]],
            [NSTextField(labelWithString: "Speakers"), channelPickers[2], channelPickers[3]]
        ])
        channels.rowSpacing = 6
        channels.columnSpacing = 12
        feedback.textColor = .secondaryLabelColor
        let content = NSStackView(views: [devicePicker, channels, feedback])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        deviceChanged()
        feedback.stringValue = "Headphones and Speakers need different assignments."
        content.frame.size = NSSize(width: max(360, content.fittingSize.width), height: content.fittingSize.height)
        alert.accessoryView = content
        updateValidation()
    }

    var selection: (OutputDevice, OutputMapping)? {
        guard let device = displayedDevice, let mapping = currentMapping, mapping.isValid(for: device.channelCount) else { return nil }
        return (device, mapping)
    }

    private var currentMapping: OutputMapping? {
        let values = channelPickers.map { $0.indexOfSelectedItem + 1 }
        guard values.allSatisfy({ $0 > 0 }) else { return nil }
        return OutputMapping(
            headphones: ChannelPair(left: UInt32(values[0]), right: UInt32(values[1])),
            speakers: ChannelPair(left: UInt32(values[2]), right: UInt32(values[3]))
        )
    }

    @objc private func deviceChanged() {
        if let displayedDevice { drafts[displayedDevice.uid] = currentMapping }
        guard devices.indices.contains(devicePicker.indexOfSelectedItem) else { return }
        let device = devices[devicePicker.indexOfSelectedItem]
        displayedDevice = device
        let mapping = drafts[device.uid] ?? preferences.mapping(for: device.uid)
        let titles = (1...device.channelCount).map { "Channel \($0)" }
        for (picker, channel) in zip(channelPickers, mapping.headphones.channels + mapping.speakers.channels) {
            picker.removeAllItems()
            picker.addItems(withTitles: titles)
            picker.selectItem(at: (1...device.channelCount).contains(channel) ? Int(channel) - 1 : -1)
        }
        updateValidation()
    }

    @objc private func updateValidation() {
        saveButton.isEnabled = selection != nil
        guard let mapping = currentMapping, let device = displayedDevice else {
            feedback.stringValue = "Choose all four channel assignments."
            return
        }
        if !mapping.headphones.isValid(for: device.channelCount) || !mapping.speakers.isValid(for: device.channelCount) {
            feedback.stringValue = "Left and right must use different channels."
        } else if mapping.headphones == mapping.speakers {
            feedback.stringValue = "Headphones and Speakers need different assignments."
        } else {
            feedback.stringValue = ""
        }
    }
}
