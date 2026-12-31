import Foundation
import Synchronization

/// Runs command line programs. Each gets a process group of its own, so stopping one
/// also stops everything it started.
enum Tool {
    /// The program ended with an error. `output` is all it wrote.
    struct Failure: Error { let code: Int32, output: [String] }

    /// Apps started from Finder do not have Homebrew's folders in their path.
    /// RE2_BUILDER_TOOLS replaces the list, for tests with make-believe or missing tools.
    static let folders = (ProcessInfo.processInfo.environment["RE2_BUILDER_TOOLS"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        .split(separator: ":").map(String.init)

    static func find(_ name: String) -> String? {
        folders.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The program's output, line by line as it appears. Cancelling the task that reads it stops the program.
    static func lines(_ command: [String], in folder: URL? = nil, environment: [String: String] = [:]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { stream in
            var variables = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            variables["PATH"] = folders.joined(separator: ":")
            variables["LANG"] = "en_US.UTF-8"
            guard let program = command[0].hasPrefix("/") ? command[0] : find(command[0]),
                  let (process, output) = spawn([program] + command.dropFirst(), folder, variables) else {
                return stream.finish(throwing: Failure(code: 127, output: ["\(command[0]) could not be started"]))
            }
            running.withLock { _ = $0.insert(process) }
            stream.onTermination = { if case .cancelled = $0 { stop(process) } }
            Thread.detachNewThread {
                var all: [String] = [], rest = Data()
                func take(_ data: Data) {
                    // Progress lines end in a carriage return.
                    for byte in data {
                        guard byte == 10 || byte == 13 else { rest.append(byte); continue }
                        if !rest.isEmpty { let line = String(decoding: rest, as: UTF8.self); all.append(line); stream.yield(line) }
                        rest.removeAll(keepingCapacity: true)
                    }
                }
                var status: Int32 = 0, ended = false
                var buffer = [UInt8](repeating: 0, count: 65536)
                while true {
                    // Something the program left behind may keep the pipe open, so the
                    // end of the program counts, not the end of the pipe.
                    var waiting = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
                    if poll(&waiting, 1, ended ? 0 : 100) > 0 {
                        let count = read(output, &buffer, buffer.count)
                        if count > 0 { take(Data(buffer[..<count])); continue }
                        if count == 0, !ended { waitpid(process, &status, 0); break }
                    }
                    if ended { break }
                    ended = waitpid(process, &status, WNOHANG) == process
                }
                take(Data([10]))
                close(output)
                running.withLock { _ = $0.remove(process) }
                let signal = status & 0x7F, code = signal == 0 ? (status >> 8) & 0xFF : 128 + signal
                stream.finish(throwing: code == 0 ? nil : Failure(code: code, output: all))
            }
        }
    }

    @discardableResult
    static func run(_ command: [String], in folder: URL? = nil, environment: [String: String] = [:]) async throws -> [String] {
        var all: [String] = []
        for try await line in lines(command, in: folder, environment: environment) { all.append(line) }
        try Task.checkCancellation()
        return all
    }

    // MARK: Stopping

    private static let running = Mutex<Set<pid_t>>([])

    private static func stop(_ process: pid_t) {
        kill(-process, SIGINT)  // the converter then removes its temporary files
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if running.withLock({ $0.contains(process) }) { kill(-process, SIGKILL) }
        }
    }
    static func stopAll() { for process in running.withLock({ $0 }) { kill(-process, SIGINT) } }

    /// Returns when nothing is running any more, so that a new build does not meet the end of the last.
    static func settle() async {
        for _ in 0..<60 where !running.withLock({ $0.isEmpty }) { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private static func spawn(_ arguments: [String], _ folder: URL?, _ variables: [String: String]) -> (pid_t, Int32)? {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return nil }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes); close(ends[1]) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, ends[1], 1)
        posix_spawn_file_actions_adddup2(&actions, ends[1], 2)
        if let folder { posix_spawn_file_actions_addchdir(&actions, folder.path(percentEncoded: false)) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var process: pid_t = 0
        let argv = arguments.map { strdup($0) } + [nil], envp = variables.map { strdup("\($0)=\($1)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        guard posix_spawn(&process, arguments[0], &actions, &attributes, argv, envp) == 0 else { close(ends[0]); return nil }
        return (process, ends[0])
    }
}
