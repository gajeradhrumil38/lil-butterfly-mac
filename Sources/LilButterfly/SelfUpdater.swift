import AppKit

/// Downloads and installs the newest release in place, then relaunches —
/// so "Update" in the menu is a single click rather than sending the user to
/// a GitHub page to copy/paste a terminal command. Mirrors what
/// scripts/install.sh does from outside the app, using the same tools
/// (curl/ditto/xattr), just orchestrated in-process.
final class SelfUpdater {
    enum UpdateError: LocalizedError {
        case missingApp
        case wrongVersion(String)
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingApp: return "The download did not contain Butterfly.app."
            case .wrongVersion(let version): return "The download is not version \(version)."
            case .commandFailed(let detail): return detail
            }
        }
    }

    /// Downloads and installs on a background queue. Once the new app is
    /// in place, `beforeRelaunch` gets a `relaunch` closure instead of
    /// this process quitting on the spot — so an on-screen "Updating..."
    /// card can play its completion and exit animation first, rather than
    /// being cut off mid-frame. `relaunch` opens the new app, then quits
    /// this one; it's safe to call more than once. `completion` fires only
    /// on failure (the old process is still around to report it).
    func update(
        downloadURL: URL,
        version: String,
        beforeRelaunch: @escaping (_ relaunch: @escaping () -> Void) -> Void,
        completion: @escaping (Error?) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try self.performUpdate(downloadURL: downloadURL, version: version)
                DispatchQueue.main.async {
                    var didRelaunch = false
                    beforeRelaunch {
                        guard !didRelaunch else { return }
                        didRelaunch = true
                        do {
                            // -n: without it `open` can just reactivate this still-running
                            // copy, which is about to quit.
                            try self.run("/usr/bin/open", ["-n", "/Applications/Butterfly.app"])
                            NSApp.terminate(nil)
                        } catch {
                            completion(error)
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    private func performUpdate(downloadURL: URL, version: String) throws {
        let fileManager = FileManager.default
        let destinationPath = "/Applications/Butterfly.app"
        // Already on disk (installed by the script or by hand while this
        // older copy kept running): only the relaunch is left to do.
        if Self.isButterflyApp(URL(fileURLWithPath: destinationPath), atLeast: version) { return }
        let tempDir = fileManager.temporaryDirectory.appendingPathComponent("butterfly-update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempDir) }

        let archivePath = tempDir.appendingPathComponent("Butterfly.zip")
        try run("/usr/bin/curl", ["-fLsS", "--proto", "=https", "--connect-timeout", "20", "--max-time", "600", downloadURL.absoluteString, "-o", archivePath.path])

        let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
        try fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", archivePath.path, extractDir.path])

        guard let sourceApp = try fileManager.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
            .first(where: { $0.lastPathComponent == "Butterfly.app" })
        else {
            throw UpdateError.missingApp
        }

        guard Self.isButterflyApp(sourceApp) else { throw UpdateError.missingApp }
        // Installing an older build than advertised would bring the update
        // dot straight back, and every click would repeat it.
        guard Self.isButterflyApp(sourceApp, atLeast: version) else { throw UpdateError.wrongVersion(version) }

        // Replacing a running app's bundle is safe on macOS: mapped pages and
        // open handles stay valid until this process exits.
        let replaceCommand = Self.installCommand(source: sourceApp.path, destination: destinationPath)

        if fileManager.isWritableFile(atPath: "/Applications") {
            try run("/bin/bash", ["-c", replaceCommand])
        } else {
            try runElevated(replaceCommand)
        }
    }

    static func isButterflyApp(_ app: URL, atLeast version: String? = nil) -> Bool {
        let contents = app.appendingPathComponent("Contents")
        guard let data = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }
        if let version {
            guard let found = info["CFBundleShortVersionString"] as? String,
                  !UpdateChecker.isNewer(version, than: found) else { return false }
        }
        return info["CFBundleIdentifier"] as? String == "com.kavii.butterfly"
            && FileManager.default.isExecutableFile(atPath: contents.appendingPathComponent("MacOS/Butterfly").path)
    }

    /// Copies the new app beside the old one, then swaps them by rename, so a
    /// failure at any step leaves a working app at `destination`.
    static func installCommand(source: String, destination: String) -> String {
        func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let new = quoted(destination + ".new")
        let old = quoted(destination + ".old")
        let dest = quoted(destination)
        return [
            "rm -rf \(new) \(old) || exit 1",
            "ditto \(quoted(source)) \(new) || { rm -rf \(new); exit 1; }",
            "xattr -dr com.apple.quarantine \(new) 2>/dev/null",
            "if [ -e \(dest) ]; then mv \(dest) \(old) || exit 1; fi",
            "mv \(new) \(dest) || { mv \(old) \(dest); exit 1; }",
            "rm -rf \(old) 2>/dev/null",
            "true",
        ].joined(separator: "\n")
    }

    private func run(_ launchPath: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        // Drain before waiting: a full pipe would block the child forever.
        let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError.commandFailed(message?.isEmpty == false ? message! : "\(launchPath) failed.")
        }
    }

    /// Prompts for the account password via the standard macOS
    /// authorization dialog — only reached if /Applications somehow isn't
    /// writable by the current user (uncommon; matches install.sh's own
    /// sudo fallback for the same case).
    private func runElevated(_ shellCommand: String) throws {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"
        try run("/usr/bin/osascript", ["-e", appleScript])
    }
}
