import Darwin
import Foundation

/// The real fsearch daemon, isolated: temp HOME and FSEARCH_ROOT. Never the
/// user's index.
final class RealDaemon {
    let home: URL
    let root: URL
    let process = Process()
    /// Write end of the watchdog pipe; only this process holds it (the child
    /// gets the read end as stdin). Closing it, or dying, makes the wrapper
    /// stop the daemon and remove `home`.
    private let watchdog = Pipe()
    var socketPath: String { home.path + "/Library/Application Support/FSearch/fsearch.sock" }

    static let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../..").standardized.path
    private static let vendor = "\(checkout)/Vendor/fsearch"

    /// Only direct SwiftPM runs without a requested snapshot may use the mutable cache.
    static func selectedPath(snapshot: String?) -> String? {
        guard let snapshot else { return vendor }
        let prefix = "\(checkout)/build/kit-daemon."
        guard snapshot.hasPrefix(prefix), snapshot.dropFirst(prefix.count).wholeMatch(of: #/[A-Za-z0-9]{6}/fsearch/#) != nil else {
            return nil
        }
        return snapshot
    }

    static var binary: URL? {
        guard let path = selectedPath(snapshot: ProcessInfo.processInfo.environment["FSEARCH_KIT_DAEMON"]) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard url.resolvingSymlinksInPath() == url.standardizedFileURL,
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            FileManager.default.isExecutableFile(atPath: path)
        else { return nil }
        return url
    }

    /// Match even a removed snapshot, but only this checkout's exact fixture commands.
    static func isFixtureCommand(_ command: String) -> Bool {
        let suffix = " serve"
        guard command.hasSuffix(suffix) else { return false }
        let path = String(command.dropLast(suffix.count))
        return path == vendor || selectedPath(snapshot: path) != nil
    }

    /// `sh -c` wrapper: $0 = binary, $1 = temp home. Starts the daemon with
    /// stdin detached, blocks reading its own stdin (the watchdog pipe) until
    /// EOF, then SIGTERM, SIGKILL after 5 s, and removes the temp dir.
    static let wrapperScript = """
        exec 2>/dev/null
        "$0" serve </dev/null >/dev/null 2>&1 &
        d=$!
        read -r _ || :
        kill "$d" 2>/dev/null
        i=0
        while kill -0 "$d" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
        kill -9 "$d" 2>/dev/null
        wait "$d" 2>/dev/null
        rm -rf "$1"
        """

    /// Kill orphaned fixture daemons from earlier, hard-killed test runs: this
    /// repo's fixture binary, parent gone (ppid 1), HOME under /private/tmp/fsk-.
    /// Anything else (the user's own daemon, live fixtures) is left alone.
    static let sweepOnce: Void = sweep()

    static func sweep() {
        for line in sh("/bin/ps", ["-axww", "-o", "pid=,ppid=,command="]).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard f.count == 3, f[1] == "1", isFixtureCommand(String(f[2])), let pid = Int32(f[0]) else { continue }
            let env = sh("/bin/ps", ["eww", "-o", "pid=,command=", "-p", String(pid)])
            guard let r = env.range(of: "HOME=/private/tmp/fsk-") else { continue }
            let home = String(env[r.lowerBound...].dropFirst(5).prefix { $0 != " " && $0 != "\n" })
            kill(pid, SIGTERM)
            for _ in 0..<50 where kill(pid, 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(atPath: home)
        }
    }

    static func sh(_ exe: String, _ args: [String]) -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    init(files: [String: String], mtimes: [String: Date] = [:]) throws {
        RealDaemon.sweepOnce
        home = URL(fileURLWithPath: "/private/tmp/fsk-\(UUID().uuidString.prefix(6))")
        root = home.appendingPathComponent("root")
        do {
            for (rel, body) in files {
                let f = root.appendingPathComponent(rel)
                try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
                try body.write(to: f, atomically: true, encoding: .utf8)
            }
            for (rel, date) in mtimes {
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: root.appendingPathComponent(rel).path)
            }
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", RealDaemon.wrapperScript, RealDaemon.binary!.path, home.path]
            process.standardInput = watchdog
            process.environment = ["HOME": home.path, "FSEARCH_ROOT": root.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch {
            // deinit does not run when init throws, so clean up here.
            try? FileManager.default.removeItem(at: home)
            throw error
        }
    }

    /// Close the watchdog pipe; the wrapper stops the daemon (<= ~5 s) and
    /// removes the temp dir. Bounded: SIGKILL the wrapper after 8 s.
    private func stop() {
        try? watchdog.fileHandleForWriting.close()
        guard process.isRunning else { return }
        for _ in 0..<80 where process.isRunning {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(at: home)
    }
}
