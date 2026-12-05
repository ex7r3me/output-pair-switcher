import AppKit
import Darwin

@main
enum Main {
    static func main() {
        let arguments = Set(CommandLine.arguments.dropFirst())
        if arguments.contains("--diagnose") || arguments.contains("--set-headphones") || arguments.contains("--set-speakers") {
            runCommandLine(arguments)
        }

        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }

    private static func runCommandLine(_ arguments: Set<String>) -> Never {
        let audio = AudioDeviceController()
        do {
            guard let name = audio.deviceName else { throw AudioError.deviceUnavailable }
            if arguments.contains("--set-headphones") { try audio.set(.headphones) }
            if arguments.contains("--set-speakers") { try audio.set(.speakers) }
            let channels = try audio.currentChannels()
            print("Device: \(name)")
            print("Preferred stereo channels: \(channels.map(String.init).joined(separator: "/"))")
            print("Speaker layout matches: \(try audio.currentPair() == nil ? "no" : "yes")")
            Darwin.exit(0)
        } catch {
            print("ERROR: \(error.localizedDescription)")
            Darwin.exit(1)
        }
    }
}
