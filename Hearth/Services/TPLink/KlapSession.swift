import Foundation

enum KlapError: LocalizedError {
    case notKlap
    case badCredentials
    case handshake(String)
    case sessionExpired
    case device(Int)

    var errorDescription: String? {
        switch self {
        case .notKlap: return "Not a TP-Link device."
        case .badCredentials: return "Your TP-Link email or password doesn't match this device. Check Settings → TP-Link Account."
        case .handshake(let s): return "TP-Link handshake failed (\(s))."
        case .sessionExpired: return "TP-Link session expired."
        case .device(let code): return "The device refused the command (error \(code))."
        }
    }
}

/// KLAP: the local encrypted HTTP protocol used by Tapo devices and newer Kasa firmware.
/// v1 (md5 auth hash) talks the classic Kasa "IOT" JSON; v2 (sha auth hash) talks Tapo "SMART" JSON.
actor KlapSession {
    enum Variant { case v1, v2 }

    let host: String
    private let username: String
    private let password: String

    private(set) var variant: Variant?
    private var key = Data()
    private var ivPrefix = Data()
    private var signatureKey = Data()
    private var seq: Int32 = 0
    private var cookie: String?
    private var ready = false
    private var handshakeTask: Task<Void, Error>?

    init(host: String, username: String, password: String) {
        self.host = host
        self.username = username
        self.password = password
    }

    static let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.allowsCellularAccess = false
        return URLSession(configuration: config)
    }()

    private static func post(_ host: String, _ path: String, _ body: Data, cookie: String?) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: "http://\(host)\(path)") else { throw NetError.unreachable }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await http.data(for: req)
        guard let httpResponse = response as? HTTPURLResponse else { throw NetError.badResponse("No HTTP response.") }
        return (data, httpResponse)
    }

    /// Cheap check used by the network scan: KLAP devices answer handshake1 with 48 bytes.
    static func looksLikeKlap(_ host: String) async -> Bool {
        do {
            let (body, resp) = try await post(host, "/app/handshake1", Data(randomBytes: 16), cookie: nil)
            return resp.statusCode == 200 && body.count == 48
        } catch {
            return false
        }
    }

    private static func authCandidates(_ user: String, _ pass: String) -> [(Variant, Data)] {
        func v2(_ u: String, _ p: String) -> Data { (Data(u.utf8).sha1 + Data(p.utf8).sha1).sha256 }
        func v1(_ u: String, _ p: String) -> Data { (Data(u.utf8).md5 + Data(p.utf8).md5).md5 }
        var pairs: [(String, String)] = [(user, pass)]
        if user.lowercased() != user { pairs.append((user.lowercased(), pass)) }
        // Factory defaults used by devices that were never bound to an account.
        pairs += [("", ""), ("kasa@tp-link.net", "kasaSetup"), ("test@tp-link.net", "test")]
        var list: [(Variant, Data)] = []
        for (u, p) in pairs {
            list.append((.v2, v2(u, p)))
            list.append((.v1, v1(u, p)))
        }
        return list
    }

    func ensureReady() async throws {
        if ready { return }
        if let running = handshakeTask {
            try await running.value
            return
        }
        let task = Task { try await self.handshake() }
        handshakeTask = task
        defer { handshakeTask = nil }
        try await task.value
    }

    private func handshake() async throws {
        ready = false
        cookie = nil
        let local = Data(randomBytes: 16)
        let (body1, r1) = try await Self.post(host, "/app/handshake1", local, cookie: nil)
        guard r1.statusCode == 200, body1.count >= 48 else {
            throw r1.statusCode == 404 ? KlapError.notKlap : KlapError.handshake("step 1, HTTP \(r1.statusCode)")
        }
        let bytes = [UInt8](body1)
        let remote = Data(bytes[0..<16])
        let serverHash = Data(bytes[16..<48])
        if let setCookie = r1.value(forHTTPHeaderField: "Set-Cookie") {
            cookie = setCookie.components(separatedBy: ";").first
        }

        var match: (Variant, Data)?
        for candidate in Self.authCandidates(username, password) {
            let auth = candidate.1
            let expected = candidate.0 == .v2 ? (local + remote + auth).sha256 : (local + auth).sha256
            if expected == serverHash {
                match = candidate
                break
            }
        }
        guard let found = match else { throw KlapError.badCredentials }
        let v = found.0
        let auth = found.1

        let payload = v == .v2 ? (remote + local + auth).sha256 : (remote + auth).sha256
        let (_, r2) = try await Self.post(host, "/app/handshake2", payload, cookie: cookie)
        guard r2.statusCode == 200 else { throw KlapError.handshake("step 2, HTTP \(r2.statusCode)") }

        let base = local + remote + auth
        key = Data([UInt8]((Data("lsk".utf8) + base).sha256)[0..<16])
        let ivFull = [UInt8]((Data("iv".utf8) + base).sha256)
        ivPrefix = Data(ivFull[0..<12])
        let seqRaw = ivFull[28..<32].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        seq = Int32(bitPattern: seqRaw)
        signatureKey = Data([UInt8]((Data("ldk".utf8) + base).sha256)[0..<28])
        variant = v
        ready = true
    }

    func request(_ payload: Data) async throws -> Data {
        try await ensureReady()
        do {
            return try await send(payload)
        } catch KlapError.sessionExpired {
            try await ensureReady()
            return try await send(payload)
        }
    }

    private func send(_ payload: Data) async throws -> Data {
        seq = seq &+ 1
        let mySeq = seq
        let seqData = Data.u32BE(UInt32(bitPattern: mySeq))
        let iv = ivPrefix + seqData
        let cipher = try AESCBC.encrypt(payload, key: key, iv: iv)
        let signature = (signatureKey + seqData + cipher).sha256
        let (body, resp) = try await Self.post(host, "/app/request?seq=\(mySeq)", signature + cipher, cookie: cookie)
        if resp.statusCode == 403 || resp.statusCode == 401 {
            ready = false
            throw KlapError.sessionExpired
        }
        guard resp.statusCode == 200, body.count > 32 else {
            throw KlapError.handshake("request, HTTP \(resp.statusCode)")
        }
        let encrypted = Data([UInt8](body)[32...])
        return try AESCBC.decrypt(encrypted, key: key, iv: iv)
    }

    // MARK: - Protocol helpers

    /// Tapo "SMART" request: {"method": ..., "params": ...}
    func smart(_ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var obj: [String: Any] = [
            "method": method,
            "request_time_milis": Int(Date().timeIntervalSince1970 * 1000),
        ]
        if let params { obj["params"] = params }
        let raw = try await request(try JSONSerialization.data(withJSONObject: obj))
        guard let resp = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw NetError.badResponse("Unexpected reply from Tapo device.")
        }
        let code = resp["error_code"] as? Int ?? 0
        guard code == 0 else { throw KlapError.device(code) }
        return resp["result"] as? [String: Any] ?? [:]
    }

    /// Classic Kasa "IOT" JSON tunnelled through KLAP.
    func iot(_ json: [String: Any]) async throws -> [String: Any] {
        let raw = try await request(try JSONSerialization.data(withJSONObject: json))
        guard let resp = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw NetError.badResponse("Unexpected reply from Kasa device.")
        }
        return resp
    }
}
