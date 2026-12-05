import Foundation
import Darwin

// MARK: - Subprocess Execution Helper (Deadlock-Free, Safe Teardown, Filtered Env)

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
    let timedOut: Bool
}

enum BinaryLocator {
    static func searchDirectories(home: String = NSHomeDirectory()) -> [String] {
        var dirs: [String] = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/share/mise/shims",
            "\(home)/.asdf/shims",
            "\(home)/Library/Application Support/fnm/aliases/default/bin",
            "\(home)/.local/share/fnm/aliases/default/bin",
            "\(home)/Library/pnpm",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/.yarn/bin",
            "\(home)/.cargo/bin"
        ]

        let nvmRoot = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmRoot) {
            let sorted = versions.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            for v in sorted.prefix(3) {
                dirs.append("\(nvmRoot)/\(v)/bin")
            }
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for entry in pathEnv.split(separator: ":").map(String.init) where !entry.isEmpty {
                if !dirs.contains(entry) {
                    dirs.append(entry)
                }
            }
        }

        for sys in ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !dirs.contains(sys) {
            dirs.append(sys)
        }
        return dirs
    }

    static func defaultPATH(home: String = NSHomeDirectory()) -> String {
        searchDirectories(home: home).joined(separator: ":")
    }

    static func find(_ name: String, home: String = NSHomeDirectory()) -> String? {
        let fm = FileManager.default
        for dir in searchDirectories(home: home) {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Minimal sanitized environment for child CLIs so unrelated API keys (e.g. DEEPSEEK_API_KEY)
    /// are never forwarded to third-party subprocesses.
    static func sanitizedChildEnvironment(overrides: [String: String?] = [:]) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        let allowlist: Set<String> = [
            "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE",
            "TERM", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
            "http_proxy", "https_proxy", "all_proxy", "no_proxy",
            "SSL_CERT_FILE", "SSL_CERT_DIR", "CODEX_HOME"
        ]
        var env: [String: String] = [:]
        for key in allowlist {
            if let val = inherited[key] {
                env[key] = val
            }
        }
        env["HOME"] = NSHomeDirectory()
        env["PATH"] = defaultPATH()
        for (key, value) in overrides {
            if let value {
                env[key] = value
            } else {
                env.removeValue(forKey: key)
            }
        }
        return env
    }
}

enum TokenFileReadResult: Equatable, Sendable {
    case missing
    case insecurePermissions
    case loaded([String: String])
}

enum ConfigPaths {
    static var configDir: String { "\(NSHomeDirectory())/.config/lmonitor" }
    static var tokensEnvPath: String { "\(configDir)/tokens.env" }
    static var cacheDir: String { "\(NSHomeDirectory())/.cache/lmonitor" }
    static var claudeCachePath: String { "\(cacheDir)/claude-usage.json" }
    static var instanceLockPath: String { "\(cacheDir)/instance.lock" }

    /// Safely reads a private env file using lstat + O_NOFOLLOW verification:
    /// rejects symlinks, foreign owners, and group/world-readable files.
    static func readTokensEnvValidated(path: String = tokensEnvPath) -> TokenFileReadResult {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            return .missing
        }
        // Reject symlinks and non-regular files.
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return .insecurePermissions
        }
        // Must be owned by the current user and not accessible to group/others.
        guard st.st_uid == getuid(), (st.st_mode & 0o077) == 0 else {
            return .insecurePermissions
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return .missing }
        defer { close(fd) }

        var fst = stat()
        guard fstat(fd, &fst) == 0,
              (fst.st_mode & S_IFMT) == S_IFREG,
              fst.st_uid == getuid(),
              (fst.st_mode & 0o077) == 0,
              fst.st_size <= 64 * 1024 else {
            return .insecurePermissions
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.readToEnd(),
              let raw = String(data: data, encoding: .utf8) else {
            return .loaded([:])
        }
        return .loaded(parseEnvString(raw))
    }

    static func parseEnvString(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            var body = trimmed
            if body.hasPrefix("export ") {
                body = String(body.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
            guard let eq = body.firstIndex(of: "=") else { continue }
            let key = String(body[..<eq]).trimmingCharacters(in: .whitespaces)
            var val = String(body[body.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                val = String(val.dropFirst().dropLast())
            }
            if !key.isEmpty { out[key] = val }
        }
        return out
    }

    /// Creates ~/.config/lmonitor/tokens.env atomically with mode 0600 if absent.
    static func ensureTokensExample() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        if lstat(tokensEnvPath, &st) != 0 {
            let template = """
            # Optional API keys for lmonitor (permissions must stay 0600)
            # DEEPSEEK_API_KEY=sk-...
            """
            _ = fm.createFile(
                atPath: tokensEnvPath,
                contents: Data(template.utf8),
                attributes: [.posixPermissions: 0o600]
            )
        }
    }
}

private enum PipeReadResult {
    case bytes(Data)
    case eof
    case wouldBlock
}

private enum PipeIO {
    static func makeNonBlocking(_ handle: FileHandle) {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    static func readOnce(_ handle: FileHandle, maxBytes: Int = 65536) -> PipeReadResult {
        var buf = [UInt8](repeating: 0, count: maxBytes)
        while true {
            let n = Darwin.read(handle.fileDescriptor, &buf, maxBytes)
            if n > 0 {
                return .bytes(Data(buf[0..<n]))
            }
            if n == 0 {
                return .eof
            }
            let err = errno
            if err == EINTR { continue }
            if err == EAGAIN || err == EWOULDBLOCK { return .wouldBlock }
            return .eof
        }
    }
}

enum SubprocessRunner {
    static func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval = 10,
        maxOutputBytes: Int = 512 * 1024,
        currentDirectory: URL? = nil,
        envOverrides: [String: String?] = [:]
    ) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                if let currentDirectory {
                    proc.currentDirectoryURL = currentDirectory
                }
                proc.environment = BinaryLocator.sanitizedChildEnvironment(overrides: envOverrides)

                let outPipe = Pipe()
                let errPipe = Pipe()
                PipeIO.makeNonBlocking(outPipe.fileHandleForReading)
                PipeIO.makeNonBlocking(errPipe.fileHandleForReading)
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                let lock = NSLock()
                var outData = Data()
                var errData = Data()
                var closed = false
                let eofGroup = DispatchGroup()

                eofGroup.enter()
                var outDone = false
                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    lock.lock()
                    if closed || outDone {
                        lock.unlock()
                        return
                    }
                    switch PipeIO.readOnce(handle, maxBytes: 65536) {
                    case .wouldBlock:
                        lock.unlock()
                    case .eof:
                        handle.readabilityHandler = nil
                        outDone = true
                        lock.unlock()
                        eofGroup.leave()
                    case .bytes(let chunk):
                        if outData.count < maxOutputBytes {
                            let remaining = maxOutputBytes - outData.count
                            outData.append(chunk.prefix(remaining))
                        }
                        lock.unlock()
                    }
                }

                eofGroup.enter()
                var errDone = false
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    lock.lock()
                    if closed || errDone {
                        lock.unlock()
                        return
                    }
                    switch PipeIO.readOnce(handle, maxBytes: 16384) {
                    case .wouldBlock:
                        lock.unlock()
                    case .eof:
                        handle.readabilityHandler = nil
                        errDone = true
                        lock.unlock()
                        eofGroup.leave()
                    case .bytes(let chunk):
                        if errData.count < 64 * 1024 {
                            let remaining = 64 * 1024 - errData.count
                            errData.append(chunk.prefix(remaining))
                        }
                        lock.unlock()
                    }
                }

                let termSem = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in
                    termSem.signal()
                }

                do {
                    try proc.run()
                } catch {
                    lock.lock()
                    closed = true
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    try? outPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForReading.close()
                    lock.unlock()
                    continuation.resume(returning: ProcessResult(
                        exitCode: -1,
                        stdout: Data(),
                        stderr: Data(error.localizedDescription.utf8),
                        timedOut: false
                    ))
                    return
                }

                let timedOut = (termSem.wait(timeout: .now() + timeout) == .timedOut)
                if timedOut {
                    proc.terminate()
                    if termSem.wait(timeout: .now() + 0.5) == .timedOut {
                        kill(proc.processIdentifier, SIGKILL)
                        _ = termSem.wait(timeout: .now() + 0.5)
                    }
                }

                // Bounded drain (200ms) so inherited grandchild FDs can never deadlock us.
                _ = eofGroup.wait(timeout: .now() + 0.2)

                // Coordinate handler teardown under lock before closing handles.
                lock.lock()
                closed = true
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                let finalOut = outData
                let finalErr = errData
                lock.unlock()

                let exitCode: Int32 = proc.isRunning ? -9 : proc.terminationStatus

                continuation.resume(returning: ProcessResult(
                    exitCode: exitCode,
                    stdout: finalOut,
                    stderr: finalErr,
                    timedOut: timedOut
                ))
            }
        }
    }
}

// MARK: - ISO-8601 Date Helper

enum DateParsers {
    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: raw) {
            return sanitizeEpoch(date)
        }
        if let dot = raw.firstIndex(of: ".") {
            let afterDot = raw.index(after: dot)
            let digitsEnd = raw[afterDot...].firstIndex(where: { !$0.isNumber }) ?? raw.endIndex
            let fracCount = raw.distance(from: afterDot, to: digitsEnd)
            if fracCount > 3 {
                let trimmed = String(raw[..<afterDot]) + String(raw[afterDot..<raw.index(afterDot, offsetBy: 3)]) + String(raw[digitsEnd...])
                if let date = withFrac.date(from: trimmed) {
                    return sanitizeEpoch(date)
                }
            }
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: raw) {
            return sanitizeEpoch(date)
        }
        return nil
    }

    static func sanitizeEpoch(_ date: Date?) -> Date? {
        guard let date else { return nil }
        return date.timeIntervalSince1970 > 31_536_000 ? date : nil
    }
}

// MARK: - Antigravity Provider (agy usage --json)

enum AntigravityProvider {
    static var isInstalled: Bool {
        BinaryLocator.find("agy") != nil
    }

    private struct Response: Decodable {
        let status: String?
        let command: CommandPayload?
    }

    private struct CommandPayload: Decodable {
        let name: String?
        let data: UsageData?
    }

    private struct UsageData: Decodable {
        let groups: [Group]?
    }

    private struct Group: Decodable {
        let name: String
        let buckets: [Bucket]
    }

    private struct Bucket: Decodable {
        let id: String
        let window: String?
        let remaining_fraction: Double?
        let reset_time: String?
    }

    static func fetch() async -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "antigravity", title: "Antigravity", icon: .antigravity)
        guard let binaryPath = BinaryLocator.find("agy") else {
            snap.availability = .hidden
            return snap
        }

        let result = await SubprocessRunner.run(
            executable: binaryPath,
            arguments: ["usage", "--json"],
            timeout: 10
        )
        let now = Date()

        if result.timedOut {
            snap.availability = .error(L10n.providerTimeout("agy"))
            return snap
        }
        guard result.exitCode == 0 else {
            snap.availability = .error(L10n.providerError("agy"))
            return snap
        }

        return parse(data: result.stdout, now: now)
    }

    static func parse(data: Data, now: Date) -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "antigravity", title: "Antigravity", icon: .antigravity)
        guard let parsed = try? JSONDecoder().decode(Response.self, from: data),
              parsed.status == "SUCCESS",
              let groups = parsed.command?.data?.groups else {
            snap.availability = .error(L10n.unknownResponse)
            return snap
        }

        var windows: [QuotaWindow] = []
        for group in groups {
            let isGemini = group.name.localizedCaseInsensitiveContains("gemini")
            let fiveHour = group.buckets.first(where: { $0.window == "5h" })
            let weekly = group.buckets.first(where: { $0.window == "weekly" })

            if isGemini {
                if let b = fiveHour {
                    let pct = b.remaining_fraction.map { max(0, min(100, $0 * 100)) }
                    windows.append(QuotaWindow(
                        id: "agy-\(b.id)",
                        label: "Gemini 5h",
                        icon: .gemini,
                        remainingPercent: pct,
                        resetsAt: DateParsers.parseISO8601(b.reset_time),
                        measuredAt: now,
                        staleAfter: 1800
                    ))
                }
                if let b = weekly {
                    let pct = b.remaining_fraction.map { max(0, min(100, $0 * 100)) }
                    windows.append(QuotaWindow(
                        id: "agy-\(b.id)",
                        label: "Gemini 7d",
                        icon: .gemini,
                        remainingPercent: pct,
                        resetsAt: DateParsers.parseISO8601(b.reset_time),
                        measuredAt: now,
                        staleAfter: 1800
                    ))
                }
            } else {
                // Select the binding (lowest known remaining) active bucket so expired/null buckets never mask an active cap.
                let knownBuckets = group.buckets.filter { $0.remaining_fraction != nil }
                let activeKnown = knownBuckets.filter { b in
                    guard let reset = DateParsers.parseISO8601(b.reset_time) else { return true }
                    return reset > now
                }
                let pool = activeKnown.isEmpty ? knownBuckets : activeKnown
                let chosen = pool.min(by: { ($0.remaining_fraction ?? 1.0) < ($1.remaining_fraction ?? 1.0) })
                    ?? weekly
                    ?? fiveHour
                if let b = chosen {
                    let pct = b.remaining_fraction.map { max(0, min(100, $0 * 100)) }
                    let label = formatNonGeminiLabel(group.name)
                    windows.append(QuotaWindow(
                        id: "agy-\(group.name)-\(b.id)",
                        label: label,
                        icon: .antigravity,
                        remainingPercent: pct,
                        resetsAt: DateParsers.parseISO8601(b.reset_time),
                        measuredAt: now,
                        staleAfter: 1800
                    ))
                }
            }
        }

        snap.windows = windows
        snap.measuredAt = now
        snap.availability = windows.isEmpty ? .empty(L10n.noData) : .ready
        return snap
    }

    private static func formatNonGeminiLabel(_ rawName: String) -> String {
        let lower = rawName.lowercased()
        if lower.contains("claude") && lower.contains("gpt") {
            return "Claude & GPT"
        }
        return rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - OpenAI Codex Provider (codex app-server account/rateLimits/read)

enum CodexProvider {
    static var isInstalled: Bool {
        BinaryLocator.find("codex") != nil
    }

    private struct RPCEnvelope: Decodable {
        let id: Int?
        let result: RateLimitsResult?
        let error: RPCError?
    }

    struct RPCError: Decodable, Sendable {
        let code: Int?
        let message: String?
    }

    struct RateLimitsResult: Decodable, Sendable {
        let ordinaryUsageAllowed: Bool?
        let rateLimits: RateLimitBucket?
    }

    struct RateLimitBucket: Decodable, Sendable {
        let primary: WindowPayload?
        let secondary: WindowPayload?
    }

    struct WindowPayload: Decodable, Sendable {
        let usedPercent: Double?
        let windowDurationMins: Int?
        let resetsAt: Double?
    }

    static func fetch() async -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "codex", title: "Codex", icon: .openai)
        guard let binaryPath = BinaryLocator.find("codex") else {
            snap.availability = .hidden
            return snap
        }

        var outcome = await fetchViaAppServer(binaryPath: binaryPath, timeout: 15)
        // Retry once ONLY on transient timeout or unexpected EOF, never on permanent RPC errors.
        if case .timedOut = outcome {
            try? await Task.sleep(for: .milliseconds(1500))
            outcome = await fetchViaAppServer(binaryPath: binaryPath, timeout: 15)
        }
        let now = Date()

        switch outcome {
        case .timedOut:
            snap.availability = .error(L10n.providerTimeout("codex"))
            return snap
        case .rpcError(let msg):
            let lower = msg.lowercased()
            if lower.contains("auth") || lower.contains("login") || lower.contains("sign") || lower.contains("unauthenticated") {
                snap.availability = .error(L10n.signInRequired)
            } else {
                snap.availability = .error(L10n.providerError("codex"))
            }
            return snap
        case .failed:
            snap.availability = .error(L10n.unknownResponse)
            return snap
        case .success(let result):
            return buildSnapshot(result: result, now: now)
        }
    }

    static func buildSnapshot(result: RateLimitsResult, now: Date) -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "codex", title: "Codex", icon: .openai)
        let usageBlocked = (result.ordinaryUsageAllowed == false)
        var windows: [QuotaWindow] = []
        if let primary = result.rateLimits?.primary {
            windows.append(makeWindow(id: "codex-primary", payload: primary, now: now, usageBlocked: usageBlocked))
        }
        if let secondary = result.rateLimits?.secondary {
            windows.append(makeWindow(id: "codex-secondary", payload: secondary, now: now, usageBlocked: usageBlocked))
        }
        if windows.isEmpty && usageBlocked {
            snap.availability = .error(L10n.usageBlocked)
            return snap
        }
        snap.windows = windows
        snap.measuredAt = now
        snap.availability = windows.isEmpty ? .empty(L10n.noData) : .ready
        return snap
    }

    static func makeWindow(id: String, payload: WindowPayload, now: Date, usageBlocked: Bool = false) -> QuotaWindow {
        let remaining = payload.usedPercent.map { max(0, min(100, 100.0 - $0)) }
        let reset = payload.resetsAt.flatMap { DateParsers.sanitizeEpoch(Date(timeIntervalSince1970: $0)) }
        let label = formatWindowLabel(minutes: payload.windowDurationMins)
        return QuotaWindow(
            id: id,
            label: label,
            icon: .openai,
            remainingPercent: remaining,
            resetsAt: reset,
            measuredAt: now,
            staleAfter: 1800,
            explicitTone: usageBlocked ? .critical : nil,
            detailTooltip: usageBlocked ? L10n.usageBlocked : nil
        )
    }

    static func formatWindowLabel(minutes: Int?) -> String {
        guard let minutes else { return "Codex" }
        switch minutes {
        case 10080: return "Codex 7d"
        case 300: return "Codex 5h"
        case let m where m % 1440 == 0: return "Codex \(m / 1440)d"
        case let m where m % 60 == 0: return "Codex \(m / 60)h"
        default: return "Codex \(minutes)m"
        }
    }

    private enum FetchOutcome: Sendable {
        case success(RateLimitsResult)
        case rpcError(String)
        case timedOut
        case failed
    }

    private static func fetchViaAppServer(binaryPath: String, timeout: TimeInterval) async -> FetchOutcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: binaryPath)
                proc.arguments = ["app-server"]
                proc.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                proc.environment = BinaryLocator.sanitizedChildEnvironment()

                let inPipe = Pipe()
                let outPipe = Pipe()
                let errPipe = Pipe()
                PipeIO.makeNonBlocking(outPipe.fileHandleForReading)
                PipeIO.makeNonBlocking(errPipe.fileHandleForReading)
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                let lock = NSLock()
                var buffer = Data()
                let maxBufferBytes = 512 * 1024
                var sentRateLimitReq = false
                var closed = false
                var outcome: FetchOutcome? = nil
                var signaled = false
                let sem = DispatchSemaphore(value: 0)

                func finish(_ result: FetchOutcome) {
                    lock.lock()
                    defer { lock.unlock() }
                    if !signaled {
                        outcome = result
                        signaled = true
                        sem.signal()
                    }
                }

                func sendJSON(_ dict: [String: Any]) {
                    guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
                    var line = data
                    line.append(0x0A)
                    lock.lock()
                    let isClosed = closed
                    lock.unlock()
                    guard !isClosed else { return }
                    try? inPipe.fileHandleForWriting.write(contentsOf: line)
                }

                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    lock.lock()
                    if closed {
                        lock.unlock()
                        return
                    }
                    if case .eof = PipeIO.readOnce(handle, maxBytes: 16384) {
                        handle.readabilityHandler = nil
                    }
                    lock.unlock()
                }

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    lock.lock()
                    if closed {
                        lock.unlock()
                        return
                    }
                    let chunk: Data
                    switch PipeIO.readOnce(handle, maxBytes: 65536) {
                    case .wouldBlock:
                        lock.unlock()
                        return
                    case .eof:
                        handle.readabilityHandler = nil
                        lock.unlock()
                        finish(.failed)
                        return
                    case .bytes(let data):
                        chunk = data
                    }
                    if buffer.count + chunk.count > maxBufferBytes {
                        handle.readabilityHandler = nil
                        lock.unlock()
                        finish(.failed)
                        return
                    }
                    buffer.append(chunk)
                    var lines: [Data] = []
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[..<nl])
                        buffer.removeSubrange(...nl)
                        if !line.isEmpty { lines.append(line) }
                    }
                    lock.unlock()

                    for line in lines {
                        guard let env = try? JSONDecoder().decode(RPCEnvelope.self, from: line) else { continue }
                        if env.id == 1 {
                            if let err = env.error {
                                finish(.rpcError(err.message ?? "init error"))
                                return
                            }
                            var shouldSend = false
                            lock.lock()
                            if !sentRateLimitReq {
                                sentRateLimitReq = true
                                shouldSend = true
                            }
                            lock.unlock()
                            if shouldSend {
                                sendJSON(["jsonrpc": "2.0", "method": "initialized", "params": [:]])
                                sendJSON(["jsonrpc": "2.0", "id": 2, "method": "account/rateLimits/read", "params": [:]])
                            }
                        } else if env.id == 2 {
                            if let err = env.error {
                                finish(.rpcError(err.message ?? "rateLimits error"))
                            } else if let res = env.result {
                                finish(.success(res))
                            } else {
                                finish(.failed)
                            }
                            return
                        }
                    }
                }

                let exitSem = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in
                    exitSem.signal()
                }

                do {
                    try proc.run()
                } catch {
                    lock.lock()
                    closed = true
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    try? inPipe.fileHandleForWriting.close()
                    try? outPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForReading.close()
                    lock.unlock()
                    continuation.resume(returning: .failed)
                    return
                }

                sendJSON([
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "initialize",
                    "params": ["clientInfo": ["name": "lmonitor", "version": "2.0"]]
                ])

                let timedOut = (sem.wait(timeout: .now() + timeout) == .timedOut)

                lock.lock()
                closed = true
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                try? inPipe.fileHandleForWriting.close()
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                let resolvedOutcome = outcome
                lock.unlock()

                if proc.isRunning {
                    proc.terminate()
                    if exitSem.wait(timeout: .now() + 0.5) == .timedOut {
                        kill(proc.processIdentifier, SIGKILL)
                        _ = exitSem.wait(timeout: .now() + 0.5)
                    }
                }

                if let resolvedOutcome {
                    continuation.resume(returning: resolvedOutcome)
                } else if timedOut {
                    continuation.resume(returning: .timedOut)
                } else {
                    continuation.resume(returning: .failed)
                }
            }
        }
    }
}

// MARK: - Claude Code Provider (Official statusLine Local Cache — Zero Keychain, Zero Token Spend)

enum ClaudeProvider {
    static var cachePath: String { ConfigPaths.claudeCachePath }

    static var isLikelyInstalled: Bool {
        BinaryLocator.find("claude") != nil || FileManager.default.fileExists(atPath: cachePath)
    }

    struct CachePayload: Codable {
        let recordedAt: Double
        let model: String?
        let fiveHour: Window?
        let sevenDay: Window?
    }

    struct Window: Codable {
        let usedPercentage: Double?
        let resetsAt: Double?
    }

    static func readCache(path: String = cachePath) -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "claude", title: "Claude", icon: .claude, staleAfter: 3600)
        if let payload = loadCachePayload(path: path) {
            return snapshot(from: payload)
        }
        if BinaryLocator.find("claude") != nil {
            snap.availability = .empty(L10n.claudeSetupHint)
        } else {
            snap.availability = .hidden
        }
        return snap
    }

    static func fetch() async -> AIProviderSnapshot {
        readCache()
    }

    static func loadCachePayload(path: String = cachePath) -> CachePayload? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(CachePayload.self, from: data) else {
            return nil
        }
        return payload
    }

    static func snapshot(from payload: CachePayload) -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "claude", title: "Claude", icon: .claude, staleAfter: 3600)
        let recordedAt = Date(timeIntervalSince1970: payload.recordedAt)
        var windows: [QuotaWindow] = []

        if let w = payload.fiveHour, let used = w.usedPercentage {
            let reset = w.resetsAt.flatMap { DateParsers.sanitizeEpoch(Date(timeIntervalSince1970: $0)) }
            let standby = (reset == nil && used <= 0.01)
            windows.append(QuotaWindow(
                id: "claude-5h",
                label: "Claude 5h",
                icon: .claude,
                remainingPercent: max(0, min(100, 100.0 - used)),
                resetsAt: reset,
                measuredAt: recordedAt,
                staleAfter: 3600,
                isStandby: standby
            ))
        }
        if let w = payload.sevenDay, let used = w.usedPercentage {
            let reset = w.resetsAt.flatMap { DateParsers.sanitizeEpoch(Date(timeIntervalSince1970: $0)) }
            let standby = (reset == nil && used <= 0.01)
            windows.append(QuotaWindow(
                id: "claude-7d",
                label: "Claude 7d",
                icon: .claude,
                remainingPercent: max(0, min(100, 100.0 - used)),
                resetsAt: reset,
                measuredAt: recordedAt,
                staleAfter: 3600,
                isStandby: standby
            ))
        }

        snap.measuredAt = recordedAt
        snap.windows = windows
        snap.availability = windows.isEmpty ? .empty(L10n.noData) : .ready
        return snap
    }
}

// MARK: - DeepSeek Platform API Balance Provider (GET /user/balance)

enum DeepSeekProvider {
    static let usageURL = URL(string: "https://platform.deepseek.com/usage")!

    struct BalanceResponse: Decodable {
        let is_available: Bool?
        let balance_infos: [BalanceInfo]?

        struct BalanceInfo: Decodable {
            let currency: String?
            let total_balance: String?
            let granted_balance: String?
            let topped_up_balance: String?
        }
    }

    enum KeyResolution: Equatable {
        case key(String)
        case insecureFile
        case missing
    }

    private static let lock = NSLock()
    private static var retryAfter: Date = .distantPast

    static func resolveAPIKey(tokensPath: String = ConfigPaths.tokensEnvPath) -> KeyResolution {
        switch ConfigPaths.readTokensEnvValidated(path: tokensPath) {
        case .insecurePermissions:
            return .insecureFile
        case .loaded(let tokens):
            if let fromFile = tokens["DEEPSEEK_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !fromFile.isEmpty {
                return .key(fromFile)
            }
        case .missing:
            break
        }
        if let fromEnv = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fromEnv.isEmpty {
            return .key(fromEnv)
        }
        return .missing
    }

    static var isConfigured: Bool {
        if case .missing = resolveAPIKey() { return false }
        return true
    }

    static func fetch() async -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "deepseek", title: "DeepSeek", icon: .deepseek)
        let apiKey: String
        switch resolveAPIKey() {
        case .missing:
            snap.availability = .hidden
            return snap
        case .insecureFile:
            snap.availability = .error(L10n.insecureTokenFile)
            return snap
        case .key(let k):
            apiKey = k
        }

        let now = Date()
        let blockedUntil = lock.withLock { retryAfter }
        if now < blockedUntil {
            snap.availability = .error(L10n.rateLimitedRetry)
            return snap
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 8
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: URL(string: "https://api.deepseek.com/user/balance")!)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("lmonitor/2.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                snap.availability = .error(L10n.noResponse)
                return snap
            }
            if http.statusCode == 429 {
                let wait = EgressProber.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After")) ?? 300.0
                lock.withLock { retryAfter = Date().addingTimeInterval(max(60.0, wait)) }
                snap.availability = .error(L10n.rateLimitedRetry)
                return snap
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                snap.availability = .error(L10n.invalidKey)
                return snap
            }
            guard http.statusCode == 200 else {
                snap.availability = .error(L10n.httpCode(http.statusCode))
                return snap
            }
            return parse(data: data, now: Date())
        } catch {
            snap.availability = .error(L10n.noNetwork)
            return snap
        }
    }

    private static func parseDecimalString(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let val = Double(trimmed),
              val.isFinite,
              val >= 0 else {
            return nil
        }
        return val
    }

    static func parse(data: Data, now: Date) -> AIProviderSnapshot {
        var snap = AIProviderSnapshot(id: "deepseek", title: "DeepSeek", icon: .deepseek)
        guard let parsed = try? JSONDecoder().decode(BalanceResponse.self, from: data),
              let isAvailable = parsed.is_available,
              let infos = parsed.balance_infos, !infos.isEmpty else {
            snap.availability = .error(L10n.unknownResponse)
            return snap
        }

        // Validate entries strictly: reject missing/non-numeric balances instead of silently coercing to 0.
        let validEntries: [(currency: String, total: Double, granted: Double?, toppedUp: Double?)] = infos.compactMap { info in
            guard let currency = info.currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  !currency.isEmpty,
                  let total = parseDecimalString(info.total_balance) else {
                return nil
            }
            return (currency, total, parseDecimalString(info.granted_balance), parseDecimalString(info.topped_up_balance))
        }

        guard !validEntries.isEmpty else {
            snap.availability = .error(L10n.unknownResponse)
            return snap
        }

        let primary = validEntries.first(where: { $0.currency == "USD" && $0.total > 0 })
            ?? validEntries.first(where: { $0.total > 0 })
            ?? validEntries.first!

        let lowThreshold: Double = (primary.currency == "CNY") ? 35.0 : 5.0
        let tone: MetricTone
        if !isAvailable || primary.total <= 0 {
            tone = .critical
        } else if primary.total < lowThreshold {
            tone = .warning
        } else {
            tone = .healthy
        }

        let formatted = formatBalance(amount: primary.total, currency: primary.currency)
        var tooltipParts = [L10n.t("Баланс DeepSeek API: \(formatted)", "DeepSeek API balance: \(formatted)")]
        if let toppedUp = primary.toppedUp, let granted = primary.granted, (toppedUp > 0 || granted > 0) {
            let tStr = formatBalance(amount: toppedUp, currency: primary.currency)
            let gStr = formatBalance(amount: granted, currency: primary.currency)
            tooltipParts.append(L10n.t("Пополнено \(tStr) · бонус \(gStr)", "Topped up \(tStr) · granted \(gStr)"))
        }
        if !isAvailable {
            tooltipParts.append(L10n.balanceUnavailable)
        }

        snap.measuredAt = now
        snap.windows = [
            QuotaWindow(
                id: "deepseek-balance",
                label: "DeepSeek",
                icon: .deepseek,
                remainingPercent: nil,
                resetsAt: nil,
                measuredAt: now,
                staleAfter: 1800,
                displayValue: formatted,
                explicitTone: tone,
                detailTooltip: tooltipParts.joined(separator: "\n"),
                actionURL: usageURL
            )
        ]
        snap.availability = .ready
        return snap
    }

    static func formatBalance(amount: Double, currency: String) -> String {
        guard amount.isFinite else { return L10n.noData }
        let upper = currency.uppercased()
        let absVal = abs(amount)
        let sign = amount < -0.005 ? "-" : ""

        let digits: String
        if absVal >= 100 && abs(absVal - absVal.rounded()) < 0.005 {
            let fmt = NumberFormatter()
            fmt.numberStyle = .decimal
            fmt.groupingSeparator = " "
            fmt.maximumFractionDigits = 0
            fmt.minimumFractionDigits = 0
            digits = fmt.string(from: NSNumber(value: absVal.rounded())) ?? String(format: "%.0f", absVal)
        } else {
            digits = String(format: "%.2f", absVal)
        }

        switch upper {
        case "USD": return "\(sign)$\(digits)"
        case "CNY": return "\(sign)¥\(digits)"
        case "EUR": return "\(sign)€\(digits)"
        default: return "\(sign)\(digits) \(upper)"
        }
    }
}
