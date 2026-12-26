import Core
import Foundation

/// Sends a request and gives back the answer. `URLSession` in the app, a stand-in in tests.
public protocol WebTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: WebTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        // Cookies are read and sent by hand, for the one step that needs them.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw BambuProblem("Bambu’s cloud sent an answer that is not a web page.") }
        return (data, response)
    }
}

/// A printer bound to the account.
struct BoundPrinter: Equatable, Sendable {
    var serial: String
    var name: String
    var isOnline: Bool
}

/// Bambu's web service, under 3-DPO's own name. Every request says only that it comes from 3-DPO
/// and is JSON: it does not present itself as Bambu's software or a browser. A refusal is reported
/// as it is, and never worked around.
struct BambuWeb: Sendable {
    static let api = URL(string: "https://api.bambulab.com")!
    static let site = URL(string: "https://bambulab.com")!

    let transport: any WebTransport
    /// "3-DPO/1.0".
    let userAgent: String

    enum SignIn: Equatable {
        case token(String)
        case emailCode
        case twoFactor(key: String)
    }

    func signIn(email: String, password: String) async throws -> SignIn {
        let answer = try await post(Self.api, "v1/user-service/user/login", ["account": email, "password": password, "apiError": ""])
        if let token = answer["accessToken"] as? String, !token.isEmpty { return .token(token) }
        switch answer["loginType"] as? String {
        case "verifyCode":
            _ = try await post(Self.api, "v1/user-service/user/sendemail/code", ["email": email, "type": "codeLogin"])
            return .emailCode
        case "tfa":
            guard let key = answer["tfaKey"] as? String, !key.isEmpty else { throw BambuProblem("Bambu asked for a two-step sign-in without saying how to finish it.") }
            return .twoFactor(key: key)
        default:
            throw BambuProblem("Bambu did not sign you in, and did not say why.")
        }
    }

    func finish(email: String, code: String) async throws -> String {
        let answer = try await post(Self.api, "v1/user-service/user/login", ["account": email, "code": code], codes: Self.codeProblem)
        guard let token = answer["accessToken"] as? String, !token.isEmpty else {
            throw BambuProblem((answer["code"] as? Int).flatMap { Self.codeProblem($0, nil) } ?? "Bambu did not accept the code.")
        }
        return token
    }

    /// What Bambu's numbers for a code it did not take mean.
    private static func codeProblem(_ code: Int, _: String?) -> String? {
        switch code {
        case 1: "That code has expired. Sign in again for a new one."
        case 2: "That code is not right. Check the email from Bambu and type it again."
        default: nil
        }
    }

    /// Two-step sign-in is finished on Bambu's web site, which wants its own form token first.
    func finishTwoFactor(key: String, code: String) async throws -> String {
        let (_, csrfAnswer) = try await transport.send(request(Self.site.appending(path: "api/csrf")))
        let csrf = Self.cookies(csrfAnswer)["bbl_csrf_token"] ?? ""
        var request = request(Self.site.appending(path: "api/sign-in/tfa"), json: ["tfaKey": key, "tfaCode": code])
        request.setValue(csrf, forHTTPHeaderField: "x-bbl-csrf-token")
        request.setValue("bbl_csrf_token=\(csrf)", forHTTPHeaderField: "Cookie")
        let (data, answer) = try await transport.send(request)
        try Self.check(data, answer, codes: { _, _ in nil })
        guard let token = Self.cookies(answer)["token"], !token.isEmpty else { throw BambuProblem("Bambu did not accept the code.") }
        return token
    }

    func printers(token: String) async throws -> [BoundPrinter] {
        let answer = try await get("v1/iot-service/api/user/bind", token: token)
        return (answer["devices"] as? [[String: Any]] ?? []).compactMap { device in
            guard let serial = device["dev_id"] as? String, !serial.isEmpty else { return nil }
            let name = (device["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (device["dev_product_name"] as? String) ?? "Printer"
            return BoundPrinter(serial: serial, name: name, isOnline: device["online"] as? Bool ?? false)
        }
    }

    /// The name the printer's messages are read under: `u_` and the account's number.
    func mqttUsername(token: String) async throws -> String {
        if let name = Self.claims(of: token)?["username"] as? String, !name.isEmpty { return name }
        let answer = try await get("v1/design-user-service/my/preference", token: token)
        if let uid = answer["uid"] as? Int { return "u_\(uid)" }
        if let uid = answer["uid"] as? String, !uid.isEmpty { return "u_\(uid)" }
        throw BambuProblem("Bambu did not say which account this is.")
    }

    // MARK: requests

    private func request(_ url: URL, json: [String: String]? = nil, token: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.httpMethod = "POST"
            request.httpBody = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        }
        return request
    }

    private func post(_ base: URL, _ path: String, _ json: [String: String], codes: @escaping (Int, String?) -> String? = { _, _ in nil }) async throws -> [String: Any] {
        let (data, answer) = try await transport.send(request(base.appending(path: path), json: json))
        try Self.check(data, answer, codes: codes)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func get(_ path: String, token: String) async throws -> [String: Any] {
        let (data, answer) = try await transport.send(request(Self.api.appending(path: path), token: token))
        try Self.check(data, answer, codes: { _, _ in nil })
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Says plainly what an answer other than success means.
    private static func check(_ data: Data, _ answer: HTTPURLResponse, codes: (Int, String?) -> String?) throws {
        guard !(200..<300).contains(answer.statusCode) else { return }
        let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = body["code"] as? Int, error = body["error"] as? String ?? body["message"] as? String
        if let code, let words = codes(code, error) { throw BambuProblem(words) }
        switch answer.statusCode {
        case 401:
            throw BambuProblem("Your Bambu sign-in has expired. Sign in again in Settings.", needsSignIn: true)
        case 400 where error != nil:
            throw BambuProblem("Bambu refused: \(error!).")
        case 403, 429:
            throw BambuProblem("Bambu’s cloud refused the request (\(answer.statusCode)). Try again later.")
        default:
            throw BambuProblem("Bambu’s cloud answered with an error (\(answer.statusCode))\(error.map { ": \($0)" } ?? "").")
        }
    }

    private static func cookies(_ answer: HTTPURLResponse) -> [String: String] {
        let fields = answer.allHeaderFields.reduce(into: [String: String]()) { fields, field in
            if let name = field.key as? String, let value = field.value as? String { fields[name] = value }
        }
        let url = answer.url ?? site
        return Dictionary(HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
    }

    /// What a pass that is a JSON web token says of itself. Bambu's are often not.
    static func claims(of token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var base64 = String(parts[1]).replacing("-", with: "+").replacing("_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
