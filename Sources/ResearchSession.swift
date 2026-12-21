import Foundation
import Darwin

// The slave becomes the child's controlling terminal. Only descriptors 0–2 are inherited.
final class ResearchPTY {
    private let master: Int32
    private let pid: pid_t
    private let reader: DispatchSourceRead
    private let writer = DispatchQueue(label: "Feynman.terminal.input")
    private var finished = false
    private var stopping = false

    init(cli: URL, directory: URL, arguments: [String], inputFile: URL? = nil, outputFile: URL? = nil, cols: Int, rows: Int,
         output: @escaping (Data) -> Void, ended: @escaping (Int32) -> Void) throws {
        var fd: Int32 = -1, slave: Int32 = -1
        var name = [CChar](repeating: 0, count: 1024)
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&fd, &slave, &name, nil, &size) == 0 else { throw Failure("无法创建本机终端。") }
        defer { close(slave) }
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)
        posix_spawn_file_actions_addopen(&actions, 0, name, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        guard let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("FeynmanTTY") else {
            close(fd); throw Failure("无法定位终端组件。")
        }
        let command = outputFile != nil ? #"input_file="$1"; answer_file="$2"; shift 2; exec "$@" < "$input_file" > "$answer_file""# : inputFile == nil ? #"exec "$@""# : #"input_file="$1"; shift; exec "$@" < "$input_file""#
        let args = [helper.path, "/bin/zsh", "-lc", command, "feynman"] + (inputFile.map { [$0.path] } ?? []) + (outputFile.map { [$0.path] } ?? []) + [cli.path] + arguments
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"; env["COLORTERM"] = "truecolor"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        let argv = args.map { strdup($0) } + [nil]
        let envp = env.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { for p in argv + envp { free(p) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, helper.path, &actions, &attr, argv, envp)
        guard result == 0 else { close(fd); throw Failure("无法启动终端：" + String(cString: strerror(result))) }
        pid = child; master = fd
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue.global(qos: .userInitiated))
        reader.setEventHandler { [weak self] in
            var bytes = [UInt8](repeating: 0, count: 32768)
            let n = read(fd, &bytes, bytes.count)
            if n > 0 { let data = Data(bytes.prefix(n)); DispatchQueue.main.async { output(data) } }
            else if n == 0 || errno != EINTR { self?.reader.cancel() }
        }
        reader.setCancelHandler { close(fd) }
        reader.resume()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var status: Int32 = 0
            while waitpid(child, &status, 0) == -1 && errno == EINTR {}
            let result = status
            DispatchQueue.main.async { [weak self] in
                self?.finished = true
                ended(result)
            }
        }
    }

    deinit { reader.cancel() }

    func input(_ bytes: Data) {
        guard !finished, !stopping else { return }
        // A dedicated duplicate remains valid even if the tab closes during a write.
        let fd = dup(master)
        guard fd >= 0 else { return }
        writer.async {
            defer { close(fd) }
            bytes.withUnsafeBytes { buffer in
                var sent = 0
                while sent < buffer.count {
                    let n = write(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent)
                    if n > 0 { sent += n } else if n == -1 && errno == EINTR { continue } else { break }
                }
            }
        }
    }
    func resize(cols: Int, rows: Int) {
        guard !finished, !stopping else { return }
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }
    func stop() {
        guard !finished, !stopping else { return }
        stopping = true
        kill(-pid, SIGHUP)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            if !finished { kill(-pid, SIGKILL) }
        }
        reader.cancel()
    }
}
