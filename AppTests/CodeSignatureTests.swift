import Foundation
import Testing
import os

@testable import FSearch

extension AppTests {
    @Suite(.serialized) @MainActor
    struct CodeSignatureTests {
        private func makeTempBundle(executableName: String = "MyTool") throws -> (root: URL, app: URL, infoPlist: URL, executable: URL) {
            let root = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("fsa-codesig-\(UUID().uuidString.prefix(8))")
            let app = root.appendingPathComponent("Tool.app")
            let contents = app.appendingPathComponent("Contents")
            let macos = contents.appendingPathComponent("MacOS")
            let resources = contents.appendingPathComponent("Resources")
            let codeSig = contents.appendingPathComponent("_CodeSignature")
            let fm = FileManager.default
            for dir in [macos, resources, codeSig] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let infoPlist = contents.appendingPathComponent("Info.plist")
            let plist = """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0">
                <dict>
                    <key>CFBundleExecutable</key>
                    <string>\(executableName)</string>
                </dict>
                </plist>
                """
            try plist.write(to: infoPlist, atomically: true, encoding: .utf8)
            let executable = macos.appendingPathComponent(executableName)
            try "binary-v1".write(to: executable, atomically: true, encoding: .utf8)
            try "resources-v1".write(to: codeSig.appendingPathComponent("CodeResources"), atomically: true, encoding: .utf8)
            return (root, app, infoPlist, executable)
        }

        /// Overwrites an existing file in place (`O_WRONLY`) without touching the parent directory's `ctime`.
        private func writeInPlace(_ url: URL, content: String) throws {
            let fd = open(url.path, O_WRONLY)
            try #require(fd >= 0)
            defer { close(fd) }
            try #require(ftruncate(fd, 0) == 0)
            let bytes = Array(content.utf8)
            let written = bytes.withUnsafeBytes { ptr in
                write(fd, ptr.baseAddress, ptr.count)
            }
            try #require(written == bytes.count)
        }

        private func ctime(_ url: URL) throws -> timespec {
            var st = stat()
            try #require(stat(url.path, &st) == 0)
            return st.st_ctimespec
        }

        @Test func inPlaceInfoPlistAndExecutableMutationInvalidatesStamp() async throws {
            let bundle = try makeTempBundle()
            defer {
                CodeSignature.reset()
                try? FileManager.default.removeItem(at: bundle.root)
            }
            CodeSignature.reset()
            CodeSignature.validator = { _, _, _ in true }

            let contents = bundle.app.appendingPathComponent("Contents")
            let macos = contents.appendingPathComponent("MacOS")

            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.checks == [.identity, .full])

            let contentsCtimeBefore = try ctime(contents)
            try writeInPlace(
                bundle.infoPlist,
                content: """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                    <plist version="1.0">
                    <dict>
                        <key>CFBundleExecutable</key>
                        <string>MyTool</string>
                        <key>CFBundleVersion</key>
                        <string>2</string>
                    </dict>
                    </plist>
                    """)
            let contentsCtimeAfter = try ctime(contents)
            #expect(contentsCtimeBefore.tv_sec == contentsCtimeAfter.tv_sec)
            #expect(contentsCtimeBefore.tv_nsec == contentsCtimeAfter.tv_nsec)

            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.checks == [.identity, .full, .identity, .full], "in-place Info.plist mutation must invalidate stamp")

            let macosCtimeBefore = try ctime(macos)
            try writeInPlace(bundle.executable, content: "binary-v2-tampered")
            let macosCtimeAfter = try ctime(macos)
            #expect(macosCtimeBefore.tv_sec == macosCtimeAfter.tv_sec)
            #expect(macosCtimeBefore.tv_nsec == macosCtimeAfter.tv_nsec)

            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(
                CodeSignature.checks == [.identity, .full, .identity, .full, .identity, .full],
                "in-place executable mutation must invalidate stamp")
        }

        @Test func ttlExpirationTriggersBackgroundRevalidationAndEvictsStaleStamps() async throws {
            let bundle = try makeTempBundle()
            defer {
                CodeSignature.reset()
                try? FileManager.default.removeItem(at: bundle.root)
            }
            CodeSignature.reset()

            let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
            let fullPasses = OSAllocatedUnfairLock(initialState: true)
            CodeSignature.now = { clock.withLock { $0 } }
            CodeSignature.validator = { _, _, flags in
                flags == CodeSignature.identityFlags || fullPasses.withLock { $0 }
            }

            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.checks == [.identity, .full])
            #expect(CodeSignature.cacheCounts == (1, 1))

            // Before TTL (5 min = 300s): cached hit, no new check.
            clock.withLock { $0 += .seconds(200) }
            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.checks == [.identity, .full])

            // Past TTL (> 300s): non-blocking true returned while background full check refreshes.
            clock.withLock { $0 += .seconds(101) }
            fullPasses.withLock { $0 = false }
            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            #expect(CodeSignature.checks == [.identity, .full, .full])
            await CodeSignature.settle()
            #expect(!CodeSignature.satisfies(bundle.app, requirement: "anchor apple"), "failed TTL refresh updates cached trust")

            // Failed full check does not re-trigger background refresh after another TTL.
            clock.withLock { $0 += .seconds(400) }
            #expect(!CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.checks == [.identity, .full, .full])

            // Mutating the bundle creates a new stamp and evicts old stamp entries for the same (path, requirement).
            fullPasses.withLock { $0 = true }
            try writeInPlace(bundle.executable, content: "binary-v2")
            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.cacheCounts == (1, 1), "stale stamp entries must be evicted")

            try writeInPlace(bundle.executable, content: "binary-v3")
            #expect(CodeSignature.satisfies(bundle.app, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.cacheCounts == (1, 1), "cache stays bounded across repeated mutations")
        }
    }
}
