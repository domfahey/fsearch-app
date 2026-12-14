import Darwin
import Foundation
import Testing

@testable import FSearchKit

struct RealDaemonPathTests {
    @Test func directTestUsesVendorAndMakeUsesOnlyItsSnapshot() {
        let vendor = "\(RealDaemon.checkout)/Vendor/fsearch"
        let snapshot = "\(RealDaemon.checkout)/build/kit-daemon.0azAZ9/fsearch"
        #expect(RealDaemon.selectedPath(snapshot: nil) == vendor)
        #expect(RealDaemon.selectedPath(snapshot: snapshot) == snapshot)
        #expect(RealDaemon.selectedPath(snapshot: vendor) == nil)
        // An earlier run may already have removed its copy when the orphan sweep runs.
        #expect(RealDaemon.isFixtureCommand("\(vendor) serve"))
        #expect(RealDaemon.isFixtureCommand("\(snapshot) serve"))
        #expect(!RealDaemon.isFixtureCommand("\(snapshot) serve --extra"))
        #expect(!RealDaemon.isFixtureCommand("\(snapshot)"))
    }

    @Test func malformedAndForeignPathsCannotSelectOrIdentifyADaemon() {
        let prefix = "\(RealDaemon.checkout)/build/kit-daemon."
        for path in [
            "", "/usr/local/bin/fsearch", "/other/Vendor/fsearch", "/other/build/kit-daemon.abc123/fsearch",
            "\(prefix)abc12/fsearch", "\(prefix)abc1234/fsearch", "\(prefix)abc12é/fsearch", "\(prefix)abc_12/fsearch",
            "\(prefix)abc123/../fsearch", "\(prefix)abc123/other", "\(prefix)abc123/fsearch.sh",
        ] {
            #expect(RealDaemon.selectedPath(snapshot: path) == nil)
            #expect(!RealDaemon.isFixtureCommand("\(path) serve"))
        }
    }

    /// A failed snapshot selection must not silently skip the integration suites.
    @Test func requestedSnapshotIsUsed() {
        if let requested = ProcessInfo.processInfo.environment["FSEARCH_KIT_DAEMON"] {
            #expect(RealDaemon.binary?.path == requested)
        }
    }
}

/// The fixture daemon must not outlive its test process. Serialized: both
/// tests start real daemons and the sweep must not race a sibling's setup.
@Suite(.serialized, .enabled(if: RealDaemon.binary != nil, "run scripts/build-daemon.sh first"))
struct RealDaemonLifetimeTests {
    private func daemonPID(under home: String) -> Int32? {
        let out = RealDaemon.sh("/bin/ps", ["-axww", "-o", "pid=,command="])
        for line in out.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2, RealDaemon.isFixtureCommand(String(fields[1])), let pid = Int32(fields[0]) else { continue }
            let env = RealDaemon.sh("/bin/ps", ["eww", "-o", "command=", "-p", String(pid)])
            if env.contains("HOME=\(home) ") || env.hasSuffix("HOME=\(home)") || env.hasSuffix("HOME=\(home)\n") { return pid }
        }
        return nil
    }

    private func waitFor(_ secs: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(secs)
        while Date() < end { if cond() { return true }; Thread.sleep(forTimeInterval: 0.1) }
        return cond()
    }

    /// Writer of the pipe (a `sleep`) is SIGKILLed: the wrapper must stop the
    /// daemon and delete the temp dir within ~6 s.
    @Test func wrapperStopsDaemonWhenPipeWriterIsKilled() throws {
        let bin = RealDaemon.binary!.path
        let home = "/private/tmp/fsk-wd\(UUID().uuidString.prefix(4))"
        try FileManager.default.createDirectory(atPath: home + "/root", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: "/bin/sleep")
        writer.arguments = ["300"]
        let pipe = Pipe()
        writer.standardOutput = pipe
        let wrapper = Process()
        wrapper.executableURL = URL(fileURLWithPath: "/bin/sh")
        wrapper.arguments = ["-c", RealDaemon.wrapperScript, bin, home]
        wrapper.standardInput = pipe.fileHandleForReading
        wrapper.environment = ["HOME": home, "FSEARCH_ROOT": home + "/root"]
        try writer.run()
        defer { if writer.isRunning { kill(writer.processIdentifier, SIGKILL); writer.waitUntilExit() } }
        try wrapper.run()
        defer {
            if wrapper.isRunning { kill(wrapper.processIdentifier, SIGKILL); wrapper.waitUntilExit() }
            if let pid = daemonPID(under: home) { kill(pid, SIGKILL) }
        }
        // Our copies of the pipe must not keep it open.
        try pipe.fileHandleForWriting.close()
        try pipe.fileHandleForReading.close()
        #expect(waitFor(10) { daemonPID(under: home) != nil })
        let pid = try #require(daemonPID(under: home))
        kill(writer.processIdentifier, SIGKILL)
        #expect(waitFor(6) { kill(pid, 0) != 0 })
        #expect(waitFor(2) { !FileManager.default.fileExists(atPath: home) })
        #expect(!wrapper.isRunning || waitFor(2) { !wrapper.isRunning })
    }

    /// An orphan (ppid 1) fixture daemon is swept; a daemon with another HOME is not.
    @Test func sweepKillsOrphanFixtureDaemonsOnly() throws {
        let bin = RealDaemon.binary!.path
        let fsk = "/private/tmp/fsk-sw\(UUID().uuidString.prefix(4))"
        let other = "/private/tmp/notfsk-sw\(UUID().uuidString.prefix(4))"
        for h in [fsk, other] { try FileManager.default.createDirectory(atPath: h + "/root", withIntermediateDirectories: true) }
        defer { for h in [fsk, other] { try? FileManager.default.removeItem(atPath: h) } }
        // The subshell exits at once, orphaning the daemons to launchd.
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = [
            "-c",
            """
            (HOME=\(fsk) FSEARCH_ROOT=\(fsk)/root "\(bin)" serve </dev/null >/dev/null 2>&1 &)
            (HOME=\(other) FSEARCH_ROOT=\(other)/root "\(bin)" serve </dev/null >/dev/null 2>&1 &)
            """,
        ]
        try sh.run()
        sh.waitUntilExit()
        defer {
            for h in [fsk, other] { if let pid = daemonPID(under: h) { kill(pid, SIGKILL) } }
        }
        #expect(waitFor(10) { daemonPID(under: fsk) != nil && daemonPID(under: other) != nil })
        let keep = try #require(daemonPID(under: other))
        RealDaemon.sweep()
        #expect(daemonPID(under: fsk) == nil)
        #expect(!FileManager.default.fileExists(atPath: fsk))
        #expect(kill(keep, 0) == 0)
    }
}
