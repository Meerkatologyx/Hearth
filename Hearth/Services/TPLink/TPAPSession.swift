import Foundation
import Network

// TPAP: the login newer Kasa/Tapo firmware switched to (e.g. HS200 fw 1.4.0, which now
// rejects KLAP). Protocol as documented by python-kasa's TPAP work (ZeliardM/python-kasa):
//   POST http://<ip>/  {"method":"login","params":{"sub_method":"pake_register",…}}
//   POST http://<ip>/  {"method":"login","params":{"sub_method":"pake_share",…}}   (SPAKE2+)
//   POST http://<ip>/stok=<stok>/ds   seq ‖ AES-128-CCM(JSON)
// Each rejected pake_share counts toward the device locking itself, so a password the
// device refused is never sent again on its own: only when the user signs in again.

enum TPAPError: LocalizedError {
    case needsLogin
    case otherOwner
    case wrongPassword(remaining: Int?)
    case notRetried
    case locked(minutes: Int?)
    case unsupported(String)
    case failed(String)
    case device(Int)
    case sessionLost

    var errorDescription: String? {
        switch self {
        case .needsLogin:
            return "This Kasa switch needs your TP-Link (Kasa app) email and password. Add them in Add Accessories → Kasa switches."
        case .otherOwner:
            return "This switch belongs to a different Kasa account than the email you entered. Use the email you sign in to the Kasa app with."
        case .wrongPassword(let remaining):
            let left = remaining.map { " The switch allows \($0) more \($0 == 1 ? "try" : "tries") before it locks for a while." } ?? ""
            return "The switch didn't accept that Kasa password.\(left) Check it, then tap Sign In & Scan Again."
        case .notRetried:
            return "The switch turned down this password earlier, so Hearth isn't retrying it (wrong tries lock the switch). Check the password, then tap Sign In & Scan Again."
        case .locked(let minutes):
            let wait = minutes.map { " for about \($0) minute\($0 == 1 ? "" : "s")" } ?? " for a while"
            return "The switch locked its login\(wait) after too many wrong passwords. Wait, then sign in again."
        case .unsupported(let s): return "This switch asks for a login Hearth doesn't support yet (\(s))."
        case .failed(let s): return "Kasa switch: \(s)"
        case .device(let code): return "The switch refused the command (error \(code))."
        case .sessionLost: return "The switch ended the session."
        }
    }

    /// Errors that mean "the login is the problem", shown in the scan as "needs your login".
    var isLoginProblem: Bool {
        switch self {
        case .needsLogin, .otherOwner, .wrongPassword, .notRetried, .locked: return true
        default: return false
        }
    }
}

/// Remembers, per device, a password it refused and any lockout, across sessions.
final class TPAPLoginGuard: @unchecked Sendable {
    static let shared = TPAPLoginGuard()
    private let lock = NSLock()
    private var rejected: [String: String] = [:]
    private var blockedUntil: [String: Date] = [:]

    static func fingerprint(_ email: String, _ password: String) -> String {
        (Data(email.utf8) + Data([0]) + Data(password.utf8)).sha256.map { String(format: "%02x", $0) }.joined()
    }

    func check(_ host: String, _ fp: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if let until = blockedUntil[host], until > Date() {
            throw TPAPError.locked(minutes: max(1, Int(until.timeIntervalSinceNow / 60) + 1))
        }
        if rejected[host] == fp { throw TPAPError.notRetried }
    }

    func reject(_ host: String, _ fp: String) {
        lock.lock()
        rejected[host] = fp
        lock.unlock()
    }

    func block(_ host: String, minutes: Int) {
        lock.lock()
        blockedUntil[host] = Date().addingTimeInterval(Double(max(1, minutes)) * 60)
        lock.unlock()
    }

    func succeeded(_ host: String) {
        lock.lock()
        rejected[host] = nil
        blockedUntil[host] = nil
        lock.unlock()
    }

    /// The user signed in again on purpose: allow one more try per device (lockouts still apply).
    func forgetRejections() {
        lock.lock()
        rejected = [:]
        lock.unlock()
    }
}

/// TP-Link's UDP discovery (port 20002), sent straight to one address (no broadcast needed).
enum TPDiscovery {
    private static let probePacket = Curve256.hex("020000010000000000000000463cb5d3")

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    /// The "result" object of the reply (device_type, mac, owner, mgt_encrypt_schm, …), or nil.
    static func query(_ host: String, timeout: Double = 2.5) async -> [String: Any]? {
        await withCheckedContinuation { (cont: CheckedContinuation<[String: Any]?, Never>) in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: 20002, using: .udp)
            let once = Once()
            let finish: @Sendable ([String: Any]?) -> Void = { value in
                guard once.claim() else { return }
                conn.cancel()
                cont.resume(returning: value)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: Data(probePacket), completion: .contentProcessed { _ in })
                    conn.receiveMessage { data, _, _, _ in
                        guard let data, data.count > 16,
                              let obj = try? JSONSerialization.jsonObject(with: Data(data.dropFirst(16))) as? [String: Any] else {
                            finish(nil)
                            return
                        }
                        finish(obj["result"] as? [String: Any])
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    static func usesTPAP(_ result: [String: Any]) -> Bool {
        if result["tpap"] is [String: Any] { return true }
        if let schm = result["mgt_encrypt_schm"] as? [String: Any],
           (schm["encrypt_type"] as? String)?.uppercased() == "TPAP" { return true }
        return false
    }
}

actor TPAPSession {
    let host: String
    private let email: String
    private let password: String

    private var cipher: TPAPCipher?
    private var stok = ""
    private var seq: UInt32 = 0
    private var loginTask: Task<Void, Error>?
    private var sending = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// -2402, -2101 (and the -404xx codes some firmware uses) mean the device dropped the session.
    private static let sessionLostCodes: Set<Int> = [-2402, -2101, -40401, -40420, -40421, 9999]

    init(host: String, email: String, password: String) {
        self.host = host
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }

    // MARK: HTTP

    /// Its own connection pool, apart from KLAP's. Tested on the HS200: once a connection has
    /// carried a KLAP request (/app/handshake1, which the scan sends first), the switch answers
    /// everything else on that connection with a bare "200 OK" HTML page.
    static let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.allowsCellularAccess = false
        config.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: config)
    }()

    private static func post(_ host: String, _ path: String, _ body: Data, json: Bool) async throws -> (Data, Int) {
        guard let url = URL(string: "http://\(host)\(path)") else { throw NetError.unreachable }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = 8
        req.setValue(json ? "application/json" : "application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await http.data(for: req)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The start of a reply, for error messages.
    private static func snippet(_ data: Data) -> String {
        let text = String(decoding: data.prefix(60), as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "empty" : text
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        guard let first = data.first, first == UInt8(ascii: "{") else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let s = v as? String { return Int(s) }
        return nil
    }

    /// Cheap, login-free check used by the network scan.
    static func looksLikeTPAP(_ host: String) async -> Bool {
        if let disc = await TPDiscovery.query(host), TPDiscovery.usesTPAP(disc) { return true }
        let body = try? JSONSerialization.data(withJSONObject: ["method": "login", "params": ["sub_method": "discover"]])
        guard let body, let res = try? await post(host, "/", body, json: true),
              let reply = jsonObject(res.0) else { return false }
        if let result = reply["result"] as? [String: Any], result["tpap"] is [String: Any] { return true }
        if let info = reply["error_info"] as? [String: Any], info["lockedMinute"] != nil { return true }
        return false
    }

    // MARK: Login

    func ensureReady() async throws {
        if cipher != nil { return }
        if let running = loginTask {
            try await running.value
            return
        }
        let task = Task { try await self.login() }
        loginTask = task
        defer { loginTask = nil }
        try await task.value
    }

    private func login() async throws {
        cipher = nil
        guard !email.isEmpty, !password.isEmpty else { throw TPAPError.needsLogin }
        let fp = TPAPLoginGuard.fingerprint(email, password)
        try TPAPLoginGuard.shared.check(host, fp)

        // Like the Kasa app: only try the account on a switch it owns (a wrong account
        // would be refused and count toward the lockout). Discovery gives md5(owner email).
        let disc = await TPDiscovery.query(host)
        var mac = (disc?["mac"] as? String) ?? ""
        if let owner = (disc?["owner"] as? String)?.lowercased(), !owner.isEmpty {
            var names: Set<String> = [email, email.lowercased()]
            if !email.contains("@") { names.formUnion(names.map { "\($0)@tplink.id" }) }
            guard names.contains(where: { TPKDF.md5Hex($0) == owner }) else { throw TPAPError.otherOwner }
        }

        // 1. pake_register: harmless, doesn't count toward the lockout.
        let userRandom = [UInt8](Data(randomBytes: 32))
        let register = try await loginStep([
            "sub_method": "pake_register",
            "username": TPKDF.md5Hex("admin"),
            "user_random": Data(userRandom).base64EncodedString(),
            "cipher_suites": [1],
            "encryption": ["aes_128_ccm"],
            "passcode_type": "userpw",
        ], fingerprint: nil)

        guard Self.intValue(register["cipher_suites"]) == 1 else {
            throw TPAPError.unsupported("cipher suite \(register["cipher_suites"].map { "\($0)" } ?? "none")")
        }
        guard (register["encryption"] as? String) == "aes_128_ccm" else {
            throw TPAPError.unsupported("encryption \(register["encryption"].map { "\($0)" } ?? "none")")
        }
        guard let devRandom = Self.b64(register["dev_random"]),
              let devSalt = Self.b64(register["dev_salt"]),
              let devShare = Self.b64(register["dev_share"]) else {
            throw TPAPError.failed("the switch's login reply was missing values")
        }
        let iterations = min(100_000, max(1, Self.intValue(register["iterations"]) ?? 10_000))
        if mac.isEmpty, let m = register["mac"] as? String { mac = m }
        let credential = try encodedPassword(register["extra_crypt"], mac: mac)

        let (w0, w1) = SPAKE2Plus.w0w1(credential: Array(credential.utf8), salt: devSalt, iterations: iterations)
        let context = TPKDF.sha256(Array("PAKE V1".utf8) + userRandom + devRandom)
        let proof: SPAKE2Plus.Output
        do {
            proof = try SPAKE2Plus.prove(w0: w0, w1: w1, x: SPAKE2Plus.randomScalar(), devShare: devShare, context: context)
        } catch {
            throw TPAPError.failed("the switch sent an invalid key")
        }

        // 2. pake_share: this one counts.
        let share: [String: Any]
        do {
            share = try await loginStep([
                "sub_method": "pake_share",
                "user_share": Data(proof.userShare).base64EncodedString(),
                "user_confirm": Data(proof.userConfirm).base64EncodedString(),
            ], fingerprint: fp)
        } catch let error as TPAPError {
            throw error
        } catch {
            // No answer: the switch may have counted the try. Don't repeat it straight away.
            TPAPLoginGuard.shared.block(host, minutes: 1)
            throw TPAPError.failed("the switch didn't answer the login (\(error.shortNetworkDescription))")
        }

        guard (share["dev_confirm"] as? String) == Data(proof.expectedDevConfirm).base64EncodedString() else {
            throw TPAPError.failed("the switch's reply didn't check out")
        }
        guard let token = share["stok"] as? String, !token.isEmpty else {
            throw TPAPError.failed("the switch didn't start a session")
        }
        let start = Self.intValue(share["start_seq"]) ?? 0
        stok = token
        seq = UInt32(truncatingIfNeeded: start)
        cipher = TPAPCipher(sharedKey: proof.sharedKey)
        TPAPLoginGuard.shared.succeeded(host)
    }

    private static func b64(_ v: Any?) -> [UInt8]? {
        guard let s = v as? String else { return nil }
        let clean = s.filter { !$0.isWhitespace }
        guard let d = Data(base64Encoded: clean), !d.isEmpty else { return nil }
        return [UInt8](d)
    }

    /// The password as the device's `extra_crypt` asks for it.
    private func encodedPassword(_ extra: Any?, mac: String) throws -> String {
        guard let extra = extra as? [String: Any], !extra.isEmpty,
              let params = extra["params"] as? [String: Any] else {
            return "\(email)/\(password)"
        }
        let type = (extra["type"] as? String ?? "").lowercased()
        switch type {
        case "password_shadow":
            switch Self.intValue(params["passwd_id"] ?? 0) ?? -1 {
            case 2:
                return TPKDF.sha1Hex(password)
            case 3:
                let hex = mac.uppercased().filter { $0.isHexDigit }
                guard hex.count == 12 else { return password }
                let pretty = stride(from: 0, to: 12, by: 2).map { i -> String in
                    let a = hex.index(hex.startIndex, offsetBy: i)
                    return String(hex[a..<hex.index(a, offsetBy: 2)])
                }.joined(separator: ":")
                return TPKDF.sha1Hex(TPKDF.md5Hex(email) + "_" + pretty)
            case 1, 5:
                throw TPAPError.unsupported("password_shadow \(Self.intValue(params["passwd_id"]) ?? 0)")
            default:
                return password
            }
        case "password_sha_with_salt":
            let user = Self.intValue(params["sha_name"]) == 0 ? "admin" : "user"
            guard let salt = Self.b64(params["sha_salt"]), let saltString = String(bytes: salt, encoding: .utf8) else {
                throw TPAPError.unsupported("password salt")
            }
            return TPKDF.sha256(Array((user + saltString + password).utf8)).map { String(format: "%02x", $0) }.joined()
        case "password_authkey":
            throw TPAPError.unsupported("password_authkey")
        default:
            return "\(email)/\(password)"
        }
    }

    /// One login POST. `fingerprint` is set for pake_share, whose refusal is remembered.
    private func loginStep(_ params: [String: Any], fingerprint: String?) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["method": "login", "params": params])
        let (data, status) = try await Self.post(host, "/", body, json: true)
        guard let reply = Self.jsonObject(data) else {
            if status == 404 { throw TPAPError.unsupported("no TPAP login on this device") }
            throw TPAPError.failed("unexpected login reply (HTTP \(status): \(Self.snippet(data)))")
        }
        let code = Self.intValue(reply["error_code"]) ?? 0
        if code == 0, let result = reply["result"] as? [String: Any] { return result }

        let info = reply["error_info"] as? [String: Any] ?? [:]
        let lockedMinutes = Self.intValue(info["lockedMinute"])
        let remaining = Self.intValue(info["remainAttempts"])
        if (lockedMinutes ?? 0) > 0 || remaining == 0 {
            TPAPLoginGuard.shared.block(host, minutes: lockedMinutes ?? 15)
            if let fingerprint { TPAPLoginGuard.shared.reject(host, fingerprint) }
            throw TPAPError.locked(minutes: lockedMinutes)
        }
        if let fingerprint {
            TPAPLoginGuard.shared.reject(host, fingerprint)
            throw TPAPError.wrongPassword(remaining: remaining)
        }
        throw TPAPError.device(code)
    }

    // MARK: Requests

    private func acquire() async {
        if !sending {
            sending = true
            return
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in waiters.append(c) }
    }

    private func release() {
        if waiters.isEmpty { sending = false } else { waiters.removeFirst().resume() }
    }

    func request(_ json: [String: Any]) async throws -> [String: Any] {
        let payload = try JSONSerialization.data(withJSONObject: json)
        try await ensureReady()
        do {
            return try await send(payload)
        } catch TPAPError.sessionLost {
            try await ensureReady()
            return try await send(payload)
        }
    }

    private func send(_ payload: Data) async throws -> [String: Any] {
        await acquire()
        defer { release() }
        guard let cipher else { throw TPAPError.sessionLost }
        let mySeq = seq
        seq &+= 1
        guard let body = cipher.encrypt([UInt8](payload), seq: mySeq) else { throw TPAPError.failed("couldn't encrypt") }
        let (data, status) = try await Self.post(host, "/stok=\(stok)/ds", Data(body), json: false)

        // A plain JSON reply is never the answer (that's always encrypted): it's an error.
        if let reply = Self.jsonObject(data) {
            let code = Self.intValue(reply["error_code"] ?? reply["err_code"]) ?? -1
            if Self.sessionLostCodes.contains(code) || status == 401 || status == 403 {
                self.cipher = nil
                throw TPAPError.sessionLost
            }
            throw TPAPError.device(code)
        }
        guard status == 200 else {
            self.cipher = nil
            if status == 401 || status == 403 || status == 404 { throw TPAPError.sessionLost }
            throw TPAPError.failed("HTTP \(status)")
        }
        guard let plain = cipher.decrypt([UInt8](data)), let obj = Self.jsonObject(Data(plain)) else {
            self.cipher = nil
            throw TPAPError.sessionLost
        }
        return obj
    }

    // MARK: Message formats

    /// SMART JSON (what the HS200 on TPAP speaks: get_device_info / set_device_info).
    func smart(_ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var obj: [String: Any] = ["method": method]
        if let params { obj["params"] = params }
        let resp = try await request(obj)
        let code = Self.intValue(resp["error_code"]) ?? 0
        guard code == 0 else { throw TPAPError.device(code) }
        return resp["result"] as? [String: Any] ?? [:]
    }

    /// Classic Kasa IOT JSON, for Kasa devices that kept it under TPAP.
    func iot(_ json: [String: Any]) async throws -> [String: Any] {
        try await request(json)
    }
}
