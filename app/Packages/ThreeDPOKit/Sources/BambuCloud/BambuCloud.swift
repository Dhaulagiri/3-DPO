import Core
import Foundation

/// Where the pass Bambu gives on signing in is kept. The Keychain in the app, memory in tests.
public protocol PassStore: Sendable {
    func pass() throws -> String?
    func save(_ pass: String) throws
    func remove() throws
}

/// The user's Bambu account: signing in, and reading what spools their printer has.
///
/// It reads and never commands. Once connected it asks the printer for its whole state one time,
/// with `pushall`, and from then on only listens: the printer sends what changes by itself. Bambu
/// asks programs like this one to keep their requests few, so nothing here asks again on a timer.
public actor BambuCloud: BambuAccount {
    static let broker = (host: "us.mqtt.bambulab.com", port: UInt16(8883))
    /// The broker closes a connection that is quiet for longer than one and a half times this.
    static let keepAlive: UInt16 = 60

    private let passes: any PassStore
    private let web: BambuWeb
    private let connect: @Sendable (String, UInt16) -> any BrokerConnection
    /// How long to wait before trying again, the first time a connection fails, and at most.
    private let retry: (first: Duration, most: Duration)
    /// How long the printer has to answer before the window says it does not.
    private let answerTime: Duration

    private var update: (@MainActor @Sendable (BambuLink) -> Void)?
    private var told: BambuLink?
    private var following: Task<Void, Never>?
    private var twoFactorKey: String?

    public init(
        passes: any PassStore, transport: any WebTransport, userAgent: String,
        connect: @escaping @Sendable (String, UInt16) -> any BrokerConnection = { NetworkBroker(host: $0, port: $1) },
        retry: (first: Duration, most: Duration) = (.seconds(30), .seconds(600)), answerTime: Duration = .seconds(30)
    ) {
        self.passes = passes
        web = BambuWeb(transport: transport, userAgent: userAgent)
        self.connect = connect
        self.retry = retry
        self.answerTime = answerTime
    }

    // MARK: BambuAccount

    public func signIn(email: String, password: String) async throws -> BambuSignInStep {
        switch try await web.signIn(email: email, password: password) {
        case .token(let pass): return try keep(pass)
        case .emailCode: return .emailCode
        case .twoFactor(let key):
            twoFactorKey = key
            return .twoFactorCode
        }
    }

    public func finish(email: String, code: String, step: BambuSignInStep) async throws -> BambuSignInStep {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if step == .twoFactorCode {
            guard let key = twoFactorKey else { throw BambuProblem("Sign in again: the two-step sign-in was started before 3-DPO was.") }
            return try keep(try await web.finishTwoFactor(key: key, code: code))
        }
        return try keep(try await web.finish(email: email, code: code))
    }

    public func signOut() async {
        following?.cancel()
        following = nil
        do {
            try passes.remove()
            tell(.signedOut)
        } catch {
            tell(.unreachable("The Keychain did not remove this sign-in, so it is still on this Mac. Choose Sign Out again."))
        }
    }

    public func follow(_ update: @escaping @MainActor @Sendable (BambuLink) -> Void) async {
        self.update = update
        told = nil
        restart()
    }

    public func stop() async {
        following?.cancel()
        following = nil
    }

    // MARK: following the printer

    private func keep(_ pass: String) throws -> BambuSignInStep {
        do { try passes.save(pass) } catch { throw BambuProblem("The Keychain did not keep the sign-in: \(error.localizedDescription)") }
        twoFactorKey = nil
        if update != nil { restart() }
        return .signedIn
    }

    private func restart() {
        following?.cancel()
        following = Task { await run() }
    }

    private func run() async {
        var wait = retry.first
        while !Task.isCancelled {
            let pass: String?
            do { pass = try passes.pass() } catch { return tell(.unreachable("The Keychain did not give 3-DPO its Bambu sign-in: \(error.localizedDescription)")) }
            guard let pass else { return tell(.signedOut) }
            tell(.connecting)
            do {
                let printers = try await web.printers(token: pass)
                guard let printer = printers.first(where: \.isOnline) ?? printers.first else { return tell(.noPrinter) }
                let username = try await web.mqttUsername(token: pass)
                try await listen(to: printer, as: username, pass: pass) { wait = self.retry.first }
                tell(.unreachable("The connection to Bambu’s cloud closed."))
            } catch let problem as BambuProblem where problem.needsSignIn {
                return tell(.expired)
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                tell(.unreachable(Self.words(error)))
            }
            try? await Task.sleep(for: wait)
            wait = min(wait * 2, retry.most)
        }
    }

    /// Returns when the broker closes the connection.
    /// - Parameter connected: Called once the broker has accepted the connection.
    private func listen(to printer: BoundPrinter, as username: String, pass: String, connected: () -> Void) async throws {
        let broker = connect(Self.broker.host, Self.broker.port)
        defer { broker.close() }
        try await withTaskCancellationHandler {
            try await broker.open()
            let id = "3dpo-" + UUID().uuidString.prefix(8).lowercased()
            try await broker.send(MQTT.connect(clientID: id, username: username, password: pass, keepAlive: Self.keepAlive))
            var reader = MQTT.Reader()
            var report = PrinterReport()
            var isAccepted = false
            let pings = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Int(Self.keepAlive) * 3 / 4))
                    if !Task.isCancelled { try? await broker.send(MQTT.ping) }
                }
            }
            defer { pings.cancel() }
            let silence = Task { [answerTime, name = printer.name] in
                try? await Task.sleep(for: answerTime)
                if !Task.isCancelled { self.tell(.unreachable("\(name) did not answer. It may be off, or not connected to the internet.")) }
            }
            defer { silence.cancel() }
            while true {
                let bytes = try await broker.receive()
                guard !bytes.isEmpty else { return }
                for packet in try reader.read(bytes) {
                    switch packet {
                    case .accepted:
                        isAccepted = true
                        connected()
                        try await broker.send(MQTT.subscribe("device/\(printer.serial)/report", id: 1))
                        try await broker.send(MQTT.publish("device/\(printer.serial)/request", Data(#"{"pushing":{"sequence_id":"0","command":"pushall"}}"#.utf8)))
                    case .refused(let code):
                        if code == 4 || code == 5 { throw BambuProblem("Bambu’s cloud did not accept the sign-in.", needsSignIn: true) }
                        throw BambuProblem("Bambu’s cloud refused the connection (\(code)).")
                    case .message(_, let payload) where isAccepted:
                        if report.read(payload), report.hasSpools {
                            silence.cancel()
                            tell(.connected(printer: printer.name, filaments: report.filaments))
                        }
                    default: break
                    }
                }
            }
        } onCancel: {
            broker.close()
        }
    }

    private func tell(_ link: BambuLink) {
        guard link != told, let update else { return }
        told = link
        Task { @MainActor in update(link) }
    }

    private static func words(_ error: any Error) -> String {
        if let problem = error as? BambuProblem { return problem.message }
        if error is MQTT.Malformed { return "Bambu’s cloud sent something 3-DPO could not read." }
        return "Bambu’s cloud could not be reached: \(error.localizedDescription)"
    }
}
