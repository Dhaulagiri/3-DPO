@testable import BambuCloud
import Core
import Foundation
import Testing

// Every serial, colour and account here is made up.

@Suite struct MQTTTests {
    @Test func connectIsMQTT311WithNameAndPassword() {
        let packet = [UInt8](MQTT.connect(clientID: "c", username: "u", password: "p", keepAlive: 60))
        #expect(packet == [0x10, 19, 0, 4, 0x4D, 0x51, 0x54, 0x54, 4, 0xC2, 0, 60, 0, 1, 0x63, 0, 1, 0x75, 0, 1, 0x70])
    }

    @Test func aLongPacketHasItsLengthInSeveralBytes() throws {
        let payload = Data(repeating: 0x41, count: 300)
        let packet = MQTT.publish("t", payload)
        #expect([UInt8](packet.prefix(3)) == [0x30, 0xAF, 0x02])  // 303 = 0x2F + 0x02 * 128
        var reader = MQTT.Reader()
        let read1 = try reader.read(packet)
        #expect(read1 == [.message(topic: "t", payload: payload)])
    }

    @Test func packetsAreReadAcrossPieces() throws {
        var reader = MQTT.Reader()
        let bytes = Data([0x20, 2, 0, 0, 0x90, 3, 0, 1, 0, 0xD0, 0])
        let read2 = try reader.read(bytes.prefix(3))
        #expect(read2 == [])
        let read3 = try reader.read(bytes.dropFirst(3).prefix(4))
        #expect(read3 == [.accepted])
        let read4 = try reader.read(bytes.dropFirst(7))
        #expect(read4 == [.subscribed, .pong])
    }

    @Test func aRefusalHasItsCode() throws {
        var reader = MQTT.Reader()
        let read5 = try reader.read(Data([0x20, 2, 0, 5]))
        #expect(read5 == [.refused(5)])
    }
}

@Suite struct PrinterReportTests {
    static func message(_ print: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: ["print": print]) }

    static let full = message([
        "ams": ["ams": [["id": "0", "humidity": "3", "tray": [
            ["id": "0", "tray_type": "PLA", "tray_color": "11AA22FF", "tray_info_idx": "GFL99", "tray_sub_brands": "", "remain": -1],
            ["id": "1", "state": 10],
            ["id": "2", "tray_type": "PETG", "tray_color": "3344CCFF", "tray_sub_brands": "PETG HF"],
            ["id": "3", "tray_type": "PLA", "tray_color": "DD5566FF"],
        ]]]],
        "vt_tray": ["id": "254", "tray_type": "", "tray_color": "00000000"],
    ])

    @Test func theFullReportGivesEverySlotInOrder() {
        var report = PrinterReport()
        let changed1 = report.read(Self.full)
        #expect(changed1)
        #expect(report.filaments == [
            LoadedFilament(.slot(1), material: "PLA", colour: "#11AA22"),
            LoadedFilament(.slot(2), material: nil, colour: nil),
            LoadedFilament(.slot(3), material: "PETG", colour: "#3344CC", name: "PETG HF"),
            LoadedFilament(.slot(4), material: "PLA", colour: "#DD5566"),
        ])
        #expect(report.filaments.map(\.label) == ["PLA · slot 1", "Empty · slot 2", "PETG · slot 3", "PLA · slot 4"])
    }

    @Test func aPartialReportChangesOnlyWhatItNames() {
        var report = PrinterReport()
        report.read(Self.full)
        let changed2 = report.read(Self.message(["ams": ["ams": [["id": "0", "tray": [["id": "3", "tray_color": "000000FF", "remain": 80]]]]]]))
        #expect(changed2)
        #expect(report.filaments[3] == LoadedFilament(.slot(4), material: "PLA", colour: "#000000"))
        #expect(report.filaments[0].colour == "#11AA22")
        // A slot that is emptied, and one that is filled.
        report.read(Self.message(["ams": ["ams": [["id": "0", "tray": [["id": "0", "state": 10], ["id": "1", "tray_type": "PLA", "tray_color": "FFFFFFFF"]]]]]]))
        #expect(report.filaments[0].isEmpty)
        #expect(report.filaments[1] == LoadedFilament(.slot(2), material: "PLA", colour: "#FFFFFF"))
    }

    @Test func otherReportsChangeNothing() {
        var report = PrinterReport()
        report.read(Self.full)
        let changed3 = report.read(Self.message(["nozzle_temper": 210]))
        #expect(!changed3)
        let changed4 = report.read(Data("not json".utf8))
        #expect(!changed4)
    }

    @Test func theSecondAMSIsSlotsFiveToEightAndTheOutsideSpoolComesLast() {
        var report = PrinterReport()
        report.read(Self.message([
            "ams": ["ams": [["id": "1", "tray": [["id": "0", "tray_type": "ABS", "tray_color": "123456FF"]]], ["id": "128", "tray": [["id": "0", "tray_type": "PLA"]]]]],
            "vt_tray": ["id": "254", "tray_type": "TPU", "tray_color": "ABCDEFFF"],
        ]))
        #expect(report.filaments.map(\.label) == ["ABS · slot 5", "TPU · outside spool"])
    }
}

/// Answers each request with what the test says, and keeps them.
final class FakeTransport: WebTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { _requests } }
    let answer: @Sendable (URLRequest) -> (Int, Any, [String: String])

    init(_ answer: @escaping @Sendable (URLRequest) -> (Int, Any, [String: String])) { self.answer = answer }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        let (status, body, headers) = answer(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (try JSONSerialization.data(withJSONObject: body), response)
    }
}

func body(_ request: URLRequest) -> [String: String] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: String] ?? [:]
}

@Suite struct BambuWebTests {
    @Test func everyRequestSaysOnlyThatItIs3DPOAndJSON() async throws {
        let transport = FakeTransport { request in
            request.url!.path.hasSuffix("bind") ? (200, ["devices": []], [:]) : (200, ["accessToken": "", "loginType": "verifyCode"], [:])
        }
        let web = BambuWeb(transport: transport, userAgent: "3-DPO/1.0")
        #expect(try await web.signIn(email: "someone@example.com", password: "pw") == .emailCode)
        _ = try await web.printers(token: "PASS")
        for request in transport.requests {
            let names = Set((request.allHTTPHeaderFields ?? [:]).keys)
            #expect(names.isSubset(of: ["User-Agent", "Content-Type", "Authorization"]), "\(names)")
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "3-DPO/1.0")
        }
        #expect(transport.requests.map(\.url!.path) == ["/v1/user-service/user/login", "/v1/user-service/user/sendemail/code", "/v1/iot-service/api/user/bind"])
        #expect(body(transport.requests[1]) == ["email": "someone@example.com", "type": "codeLogin"])
        #expect(transport.requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer PASS")
    }

    @Test func aCodeThatHasExpiredOrIsWrongIsSaidSo() async {
        for (code, words) in [(1, "expired"), (2, "not right")] {
            let web = BambuWeb(transport: FakeTransport { _ in (400, ["code": code, "error": "x"], [:]) }, userAgent: "3-DPO/1.0")
            await #expect { try await web.finish(email: "a@example.com", code: "123456") } throws: { ($0 as? BambuProblem)?.message.contains(words) == true }
        }
    }

    @Test func anExpiredPassAsksToSignInAgain() async {
        let web = BambuWeb(transport: FakeTransport { _ in (401, ["message": "unauthorized"], [:]) }, userAgent: "3-DPO/1.0")
        await #expect { try await web.printers(token: "OLD") } throws: { ($0 as? BambuProblem)?.needsSignIn == true }
    }

    @Test func theUsernameIsTheAccountsNumber() async throws {
        let web = BambuWeb(transport: FakeTransport { _ in (200, ["uid": 1234], [:]) }, userAgent: "3-DPO/1.0")
        #expect(try await web.mqttUsername(token: "OPAQUE") == "u_1234")
    }

    @Test func twoStepSignInIsFinishedWithTheSitesFormToken() async throws {
        let transport = FakeTransport { request in
            request.url!.path == "/api/csrf"
                ? (200, [:], ["Set-Cookie": "bbl_csrf_token=FORM; Path=/"])
                : (200, [:], ["Set-Cookie": "token=PASS2; Path=/; HttpOnly"])
        }
        let web = BambuWeb(transport: transport, userAgent: "3-DPO/1.0")
        #expect(try await web.finishTwoFactor(key: "KEY", code: "654321") == "PASS2")
        #expect(transport.requests[1].value(forHTTPHeaderField: "x-bbl-csrf-token") == "FORM")
        #expect(body(transport.requests[1]) == ["tfaKey": "KEY", "tfaCode": "654321"])
    }
}

/// A broker that answers as Bambu's does, and keeps what it was sent.
final class FakeBroker: BrokerConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [Data] = []
    var sent: [Data] { lock.withLock { _sent } }
    private let incoming: AsyncStream<Data>
    let deliver: AsyncStream<Data>.Continuation
    let refuse: UInt8?

    init(refuse: UInt8? = nil) {
        (incoming, deliver) = AsyncStream.makeStream()
        self.refuse = refuse
    }

    func open() async throws {}
    func send(_ bytes: Data) async throws {
        lock.withLock { _sent.append(bytes) }
        if bytes.first == 0x10 { deliver.yield(Data([0x20, 2, 0, refuse ?? 0])) }
    }
    func receive() async throws -> Data {
        for await bytes in incoming { return bytes }
        return Data()
    }
    func close() { deliver.finish() }
}

struct MemoryPasses: PassStore {
    final class Box: @unchecked Sendable {
        var pass: String?
        var keeps = false
    }
    struct Kept: Error {}
    let box = Box()
    func pass() throws -> String? { box.pass }
    func save(_ pass: String) throws { box.pass = pass }
    func remove() throws {
        if box.keeps { throw Kept() }
        box.pass = nil
    }
}

@MainActor final class Links {
    var seen: [BambuLink] = []
    func wait(for wanted: (BambuLink) -> Bool) async -> Bool {
        for _ in 0..<200 {
            if seen.contains(where: wanted) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

@Suite struct BambuCloudTests {
    static let printers: @Sendable (URLRequest) -> (Int, Any, [String: String]) = { request in
        switch request.url!.path {
        case "/v1/iot-service/api/user/bind": (200, ["devices": [["dev_id": "TESTSERIAL0001", "name": "Test printer", "online": true]]], [:])
        default: (200, ["uid": 42], [:])
        }
    }

    @Test @MainActor func itAsksForEverythingOnceAndThenListens() async throws {
        let broker = FakeBroker()
        let passes = MemoryPasses()
        try passes.save("PASS")
        let cloud = BambuCloud(passes: passes, transport: FakeTransport(Self.printers), userAgent: "3-DPO/1.0", connect: { _, _ in broker })
        let links = Links()
        await cloud.follow { links.seen.append($0) }
        #expect(await links.wait { $0 == .connecting })
        try await Task.sleep(for: .milliseconds(50))
        broker.deliver.yield(MQTT.publish("device/TESTSERIAL0001/report", PrinterReportTests.full))
        #expect(await links.wait { if case .connected(let name, let filaments) = $0 { name == "Test printer" && filaments.count == 4 } else { false } })
        // A partial report changes what is shown.
        broker.deliver.yield(MQTT.publish("device/TESTSERIAL0001/report", PrinterReportTests.message(["ams": ["ams": [["id": "0", "tray": [["id": "1", "tray_type": "PLA", "tray_color": "FFFFFFFF"]]]]]])))
        #expect(await links.wait { if case .connected(_, let filaments) = $0 { filaments[1].colour == "#FFFFFF" } else { false } })
        await cloud.stop()

        let published = broker.sent.filter { $0.first == 0x30 }
        #expect(published == [MQTT.publish("device/TESTSERIAL0001/request", Data(#"{"pushing":{"sequence_id":"0","command":"pushall"}}"#.utf8))])
        var reader = MQTT.Reader()
        let connect = [UInt8](broker.sent[0])
        #expect(connect.first == 0x10 && String(decoding: connect.suffix(4), as: UTF8.self) == "PASS")
        let read6 = try reader.read(broker.sent[1])
        #expect(read6 == [.other(0x82)])
    }

    @Test @MainActor func aRefusedPassSaysItHasExpired() async throws {
        let passes = MemoryPasses()
        try passes.save("OLD")
        let cloud = BambuCloud(passes: passes, transport: FakeTransport(Self.printers), userAgent: "3-DPO/1.0", connect: { _, _ in FakeBroker(refuse: 5) })
        let links = Links()
        await cloud.follow { links.seen.append($0) }
        #expect(await links.wait { $0 == .expired })
    }

    @Test @MainActor func withoutAPassItIsSignedOut() async {
        let cloud = BambuCloud(passes: MemoryPasses(), transport: FakeTransport(Self.printers), userAgent: "3-DPO/1.0", connect: { _, _ in FakeBroker() })
        let links = Links()
        await cloud.follow { links.seen.append($0) }
        #expect(await links.wait { $0 == .signedOut })
    }

    @Test @MainActor func aPrinterThatDoesNotAnswerIsSaidSo() async throws {
        let passes = MemoryPasses()
        try passes.save("PASS")
        let cloud = BambuCloud(passes: passes, transport: FakeTransport(Self.printers), userAgent: "3-DPO/1.0", connect: { _, _ in FakeBroker() }, answerTime: .milliseconds(50))
        let links = Links()
        await cloud.follow { links.seen.append($0) }
        #expect(await links.wait { if case .unreachable(let words) = $0 { words.hasPrefix("Test printer did not answer") } else { false } })
        await cloud.stop()
    }

    @Test @MainActor func signingInWithACodeKeepsThePassAndConnects() async throws {
        let passes = MemoryPasses()
        let transport = FakeTransport { request in
            let fields = body(request)
            if fields["code"] != nil { return (200, ["accessToken": "NEWPASS"], [:]) }
            if fields["password"] != nil { return (200, ["accessToken": "", "loginType": "verifyCode"], [:]) }
            return Self.printers(request)
        }
        let cloud = BambuCloud(passes: passes, transport: transport, userAgent: "3-DPO/1.0", connect: { _, _ in FakeBroker() })
        let links = Links()
        await cloud.follow { links.seen.append($0) }
        #expect(try await cloud.signIn(email: "a@example.com", password: "pw") == .emailCode)
        #expect(try await cloud.finish(email: "a@example.com", code: " 123456 ", step: .emailCode) == .signedIn)
        #expect(try passes.pass() == "NEWPASS")
        #expect(body(transport.requests[2]) == ["account": "a@example.com", "code": "123456"])
        #expect(await links.wait { $0 == .connecting })
        await cloud.signOut()
        #expect(try passes.pass() == nil)
        #expect(await links.wait { $0 == .signedOut })
    }

    @Test @MainActor func aSignInTheKeychainKeepsIsNotCalledSignedOut() async throws {
        let passes = MemoryPasses()
        try passes.save("PASS")
        passes.box.keeps = true
        let cloud = BambuCloud(passes: passes, transport: FakeTransport(Self.printers), userAgent: "3-DPO/1.0", connect: { _, _ in FakeBroker() })
        let links = Links()
        await cloud.follow { links.seen.append($0) }
        await cloud.signOut()
        #expect(await links.wait { if case .unreachable(let words) = $0 { words.contains("Keychain") } else { false } })
        #expect(!links.seen.contains(.signedOut))
        passes.box.keeps = false
        await cloud.signOut()
        #expect(await links.wait { $0 == .signedOut })
    }
}
