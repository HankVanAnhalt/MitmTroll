import Foundation

/// Runs the command-line tools that come with macOS, such as tar or security.
enum Command {
    struct Result {
        let status: Int32
        let output: Data
    }

    /// Runs `executable` and waits for it to exit, so don't call it on the main thread.
    /// Returns what it wrote to stdout. Its stderr goes to MitmTroll's, or nowhere if `quiet`.
    static func run(_ executable: String, _ arguments: [String], quiet: Bool = false) throws -> Result {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        if quiet { process.standardError = FileHandle.nullDevice }
        try process.run()
        // Read before waiting: a tool that fills the pipe would wait for a reader forever.
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: output)
    }

    /// Runs `script` with /bin/sh in a session of its own, so that it outlives MitmTroll, even
    /// when launchd cleans up after the Homebrew service. Its output goes to `log`.
    /// Returns its process ID; it's MitmTroll's child, so `waitpid` tells when it ends.
    static func spawnDetached(_ script: String, log: URL) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // MitmTroll ignores SIGTERM (see main.swift), and a child would inherit that, down to
        // brew: the update's timeout couldn't stop it. Nor should it inherit MitmTroll's files,
        // such as mitmdump's terminal.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF
            | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGTERM)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        // Spelled out: older compilers take the string literals for C pointers otherwise.
        let words: [String] = ["/bin/sh", "-c", script]
        var arguments: [UnsafeMutablePointer<CChar>?] = words.map { word in word.withCString { strdup($0) } }
        arguments.append(nil)
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/bin/sh", &actions, &attributes, arguments, environ)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
        return pid
    }

    /// `text` as a single word for /bin/sh.
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacing("'", with: #"'\''"#) + "'"
    }
}
