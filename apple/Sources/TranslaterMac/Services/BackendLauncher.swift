#if os(macOS)
import Darwin
import Foundation
import Observation
import TranslaterCore

enum BackendConfig {
    static let defaultsKey = "backendURL"
    static let defaultURLString = "http://127.0.0.1:8787"

    static var urlString: String {
        get {
            let stored = UserDefaults.standard.string(forKey: defaultsKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : defaultURLString
        }
        set {
            UserDefaults.standard.set(newValue, forKey: defaultsKey)
        }
    }

    static var url: URL {
        validatedURL(urlString) ?? URL(string: defaultURLString)!
    }

    static var usesDefaultURL: Bool { urlString == defaultURLString }

    /// Local ports tried when the default port is held by an unrelated service.
    static let fallbackPorts = 8788...8791

    static func validatedURL(_ string: String) -> URL? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()),
              url.host != nil
        else { return nil }
        return url
    }
}

enum BackendStatus: Equatable, Sendable {
    case unknown
    case checking
    case starting
    case connected(managed: Bool)
    case offline(String)
    /// Something answered on the backend port, but it isn't the Translater API.
    case portConflict(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var menuTitle: String {
        switch self {
        case .unknown, .checking: return "Backend: Checking…"
        case .starting: return "Backend: Starting…"
        case .connected(let managed): return managed ? "Backend: Connected (managed)" : "Backend: Connected"
        case .offline: return "Backend: Offline"
        case .portConflict: return "Backend: Port in use by another app"
        }
    }

    var detail: String? {
        switch self {
        case .offline(let reason), .portConflict(let reason): return reason
        default: return nil
        }
    }
}

/// Probes the local Translater backend and, when it's down, launches `bun run src/index.ts`
/// from the repository's `backend/` directory. Only a process this launcher spawned is ever
/// terminated; an externally started backend is left alone.
@MainActor
@Observable
final class BackendLauncher {
    private(set) var status: BackendStatus = .unknown
    private(set) var logFileURL: URL?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var expectingExit = false

    var isManagingProcess: Bool { process?.isRunning == true }

    // MARK: Probe

    func probe() async -> BackendStatus {
        await probe(BackendConfig.url)
    }

    func probe(_ url: URL) async -> BackendStatus {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 2
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let client = TranslaterClient(baseURL: url, session: session)
        do {
            _ = try await client.health()
            return .connected(managed: isManagingProcess)
        } catch let error as TranslaterClientError {
            switch error {
            case .decodingError, .httpError:
                return .portConflict(
                    "\(url.host() ?? "localhost"):\(url.port ?? 80) answers, but it isn't the Translater backend."
                )
            default:
                return .offline(error.localizedDescription)
            }
        } catch {
            return .offline("The backend at \(url.absoluteString) isn't reachable.")
        }
    }

    @discardableResult
    func refresh() async -> BackendStatus {
        if status == .unknown { status = .checking }
        let result = await probe()
        if status != .starting || result.isConnected {
            status = result
        }
        return result
    }

    // MARK: Launch

    /// Probes the backend and launches the bundled Bun backend if it is offline. When the default
    /// port is taken by an unrelated service, moves to the first fallback port that is either
    /// already serving Translater or free (and persists that URL for Settings and next launch).
    @discardableResult
    func ensureRunning() async -> BackendStatus {
        status = .checking
        let probed = await probe()
        switch probed {
        case .offline:
            return await launch()
        case .portConflict where BackendConfig.usesDefaultURL:
            for port in BackendConfig.fallbackPorts {
                let candidate = URL(string: "http://127.0.0.1:\(port)")!
                switch await probe(candidate) {
                case .connected(let managed):
                    BackendConfig.urlString = candidate.absoluteString
                    status = .connected(managed: managed)
                    return status
                case .offline:
                    BackendConfig.urlString = candidate.absoluteString
                    return await launch()
                default:
                    continue
                }
            }
            status = probed
            return probed
        default:
            status = probed
            return probed
        }
    }

    func restart() async {
        terminate()
        try? await Task.sleep(for: .milliseconds(400))
        await ensureRunning()
    }

    @discardableResult
    func launch() async -> BackendStatus {
        if isManagingProcess {
            return await waitUntilHealthy()
        }

        guard Self.isLocal(BackendConfig.url) else {
            status = .offline("Remote backend at \(BackendConfig.urlString) is offline. Only a local backend can be started.")
            return status
        }

        let process = Process()
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = Self.searchPath(existing: environment["PATH"])
        environment["HOST"] = BackendConfig.url.host() ?? "127.0.0.1"
        environment["PORT"] = String(BackendConfig.url.port ?? 8787)

        if let bundledBinary = Self.resolveBundledBackendExecutable() {
            let backendRoot = bundledBinary.deletingLastPathComponent()
            process.executableURL = bundledBinary
            process.arguments = []
            process.currentDirectoryURL = backendRoot
            environment["TRANSLATER_PUBLIC_DIR"] = backendRoot.appending(path: "public").path
        } else {
            guard let backendDir = Self.resolveBackendDirectory() else {
                status = .offline("Couldn't find the bundled backend or backend/src/index.ts. Set TRANSLATER_BACKEND_DIR to the backend folder.")
                return status
            }
            guard let bun = Self.resolveBunExecutable() else {
                status = .offline("Bun isn't installed. Install it from bun.sh, then retry.")
                return status
            }
            process.executableURL = bun
            process.arguments = ["run", "src/index.ts"]
            process.currentDirectoryURL = backendDir
        }

        process.environment = environment

        if let logURL = Self.prepareLogFile(), let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            process.standardOutput = handle
            process.standardError = handle
            logFileURL = logURL
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        process.terminationHandler = { [weak self] finished in
            let code = finished.terminationStatus
            Task { @MainActor in self?.processDidExit(code: code) }
        }

        status = .starting
        do {
            try process.run()
        } catch {
            status = .offline("Couldn't start Bun: \(error.localizedDescription)")
            return status
        }
        expectingExit = false
        self.process = process
        return await waitUntilHealthy()
    }

    private func waitUntilHealthy() async -> BackendStatus {
        status = .starting
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            guard isManagingProcess else { break }
            let result = await probe()
            switch result {
            case .connected, .portConflict:
                status = result
                return result
            default:
                break
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        if !isManagingProcess {
            status = .offline("The backend exited during startup. See \(logFileURL?.path ?? "the backend log").")
        } else {
            status = .offline("The backend didn't become healthy within 15 seconds.")
        }
        return status
    }

    private func processDidExit(code: Int32) {
        process = nil
        guard !expectingExit else { return }
        status = .offline("The managed backend stopped (exit code \(code)).")
    }

    // MARK: Terminate

    /// Synchronously stops the backend process this launcher spawned (SIGTERM, then SIGKILL).
    func terminate() {
        guard let process, process.isRunning else {
            self.process = nil
            return
        }
        expectingExit = true
        process.terminate()
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        self.process = nil
    }

    // MARK: Resolution helpers

    nonisolated static func resolveBundledBackendExecutable() -> URL? {
        guard let resourceURL = Bundle.main.resourceURL else { return nil }
        let candidate = resourceURL.appending(path: "backend/translater-backend")
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    nonisolated static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    nonisolated static func resolveBackendDirectory() -> URL? {
        let fileManager = FileManager.default

        func backendDir(at candidate: URL) -> URL? {
            if fileManager.fileExists(atPath: candidate.appending(path: "src/index.ts").path) {
                return candidate
            }
            let nested = candidate.appending(path: "backend")
            if fileManager.fileExists(atPath: nested.appending(path: "src/index.ts").path) {
                return nested
            }
            return nil
        }

        var explicit: [URL] = []
        if let env = ProcessInfo.processInfo.environment["TRANSLATER_BACKEND_DIR"], !env.isEmpty {
            explicit.append(URL(fileURLWithPath: (env as NSString).expandingTildeInPath))
        }
        if let embedded = Bundle.main.object(forInfoDictionaryKey: "TranslaterBackendDir") as? String, !embedded.isEmpty {
            explicit.append(URL(fileURLWithPath: embedded))
        }
        for candidate in explicit {
            if let found = backendDir(at: candidate) { return found }
        }

        var roots: [URL] = []
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            roots.append(executable.deletingLastPathComponent())
        }
        roots.append(URL(fileURLWithPath: fileManager.currentDirectoryPath))

        for root in roots {
            var current = root
            for _ in 0..<10 {
                if let found = backendDir(at: current) { return found }
                let parent = current.deletingLastPathComponent()
                if parent.path == current.path { break }
                current = parent
            }
        }
        return nil
    }

    nonisolated static func searchPath(existing: String?) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let preferred = ["\(home)/.bun/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (existing ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (preferred + current).filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    nonisolated static func resolveBunExecutable() -> URL? {
        let fileManager = FileManager.default
        for directory in searchPath(existing: ProcessInfo.processInfo.environment["PATH"]).split(separator: ":") {
            let candidate = "\(directory)/bun"
            if fileManager.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    private nonisolated static func prepareLogFile() -> URL? {
        let fileManager = FileManager.default
        guard let library = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        let directory = library.appending(path: "Logs/Translater", directoryHint: .isDirectory)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "backend.log")
        if !fileManager.fileExists(atPath: file.path) {
            fileManager.createFile(atPath: file.path, contents: nil)
        }
        return file
    }
}
#endif
