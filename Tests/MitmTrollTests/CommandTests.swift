import Foundation
import Testing
@testable import MitmTroll

struct CommandTests {
    /// MitmTroll ignores SIGTERM; the update's timeout relies on its script not doing so.
    @Test func detachedScriptsCanBeTerminated() throws {
        let previous = signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, previous) }
        let log = FileManager.default.temporaryDirectory.appending(path: "mitmtroll-test-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }

        let pid = try Command.spawnDetached("kill -TERM $$; sleep 5", log: log)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        #expect(status & 0x7F == SIGTERM, "killed by SIGTERM, not exited after the sleep")
    }
}
