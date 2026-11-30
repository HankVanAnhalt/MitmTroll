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
}
