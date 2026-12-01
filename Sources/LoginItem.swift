import AppKit
import ServiceManagement

enum LoginItem {
    enum Status { case off, on, approvalRequired }

    static var status: Status {
        if #available(macOS 13, *) {
            switch SMAppService.mainApp.status {
            case .enabled: return .on
            case .requiresApproval: return .approvalRequired
            default: break
            }
        }
        return FileManager.default.fileExists(atPath: legacyFile.path) ? .on : .off
    }

    static func setEnabled(_ enabled: Bool) throws {
        if #available(macOS 13, *) {
            let service = SMAppService.mainApp
            if enabled {
                try service.register()
            } else {
                if service.status == .enabled || service.status == .requiresApproval {
                    try service.unregister()
                }
                try removeLegacy()
            }
            return
        }
        if enabled {
            try FileManager.default.createDirectory(at: legacyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let agent: [String: Any] = [
                "Label": label,
                "ProgramArguments": ["/usr/bin/open", "-gj", Bundle.main.bundleURL.path],
                "RunAtLoad": true
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
            try data.write(to: legacyFile, options: .atomic)
        } else {
            try removeLegacy()
        }
    }

    private static func removeLegacy() throws {
        let service = "gui/\(getuid())/\(label)"
        if launchctl("print", service) == 0, launchctl("bootout", service) != 0 {
            throw CocoaError(.fileWriteUnknown)
        }
        if FileManager.default.fileExists(atPath: legacyFile.path) {
            try FileManager.default.removeItem(at: legacyFile)
        }
    }

    private static let label = "com.bowwow.thsr.touchbar.login"
    private static var legacyFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    private static func launchctl(_ action: String, _ service: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = [action, service]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
