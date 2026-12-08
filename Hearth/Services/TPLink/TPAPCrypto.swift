import Foundation
import CryptoKit
import CommonCrypto
import Security

// The cryptography behind TP-Link's TPAP login (newer Kasa/Tapo firmware, e.g. HS200 fw 1.4.0):
// SPAKE2+ (RFC 9383) on P-256 with SHA-256 / HKDF-SHA256 / HMAC-SHA256, then AES-128-CCM.
// CryptoKit has no raw elliptic-curve point arithmetic, so the P-256 math is done here.
// This file depends only on Foundation, CryptoKit and CommonCrypto so it can be
// self-tested on its own (see Tests/CryptoSelfTest).

// MARK: - 256-bit unsigned integers (little-endian 64-bit limbs)

typealias U256 = [UInt64]

enum BigOps {
    static let zero: U256 = [0, 0, 0, 0]

    static func fromHex(_ s: String) -> U256 {
        let hex = String(repeating: "0", count: max(0, 64 - s.count)) + s
        let chars = Array(hex)
        var limbs = zero
        for i in 0..<4 {
            let start = 64 - 16 * (i + 1)
            limbs[i] = UInt64(String(chars[start..<(start + 16)]), radix: 16) ?? 0
        }
        return limbs
    }

    static func fromBE(_ b: [UInt8]) -> U256 {
        precondition(b.count == 32)
        var limbs = zero
        for i in 0..<4 {
            var v: UInt64 = 0
            let start = 32 - 8 * (i + 1)
            for k in 0..<8 { v = (v << 8) | UInt64(b[start + k]) }
            limbs[i] = v
        }
        return limbs
    }

    static func toBE(_ a: U256) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<4 {
            let start = 32 - 8 * (i + 1)
            for k in 0..<8 { out[start + k] = UInt8(truncatingIfNeeded: a[i] >> (56 - 8 * UInt64(k))) }
        }
        return out
    }

    /// -1, 0, 1. Works for any equal limb count.
    static func cmp(_ a: [UInt64], _ b: [UInt64]) -> Int {
        var i = a.count - 1
        while i >= 0 {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    static func add(_ a: [UInt64], _ b: [UInt64]) -> ([UInt64], UInt64) {
        var out = a
        var carry: UInt64 = 0
        for i in 0..<a.count {
            let (s1, o1) = a[i].addingReportingOverflow(b[i])
            let (s2, o2) = s1.addingReportingOverflow(carry)
            out[i] = s2
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        return (out, carry)
    }

    static func sub(_ a: [UInt64], _ b: [UInt64]) -> ([UInt64], UInt64) {
        var out = a
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let (d1, o1) = a[i].subtractingReportingOverflow(b[i])
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        return (out, borrow)
    }

    static func isZero(_ a: [UInt64]) -> Bool { a.allSatisfy { $0 == 0 } }

    static func bit(_ a: U256, _ i: Int) -> Bool { (a[i / 64] >> UInt64(i % 64)) & 1 == 1 }

    /// A big-endian number of any length, reduced modulo m (bit by bit; used a few times per login).
    static func mod(_ bytes: [UInt8], _ m: U256) -> U256 {
        var r: [UInt64] = [0, 0, 0, 0, 0]
        let m5 = m + [0]
        for byte in bytes {
            for bitIndex in stride(from: 7, through: 0, by: -1) {
                var carry = UInt64((byte >> UInt8(bitIndex)) & 1)
                for i in 0..<5 {
                    let next = r[i] >> 63
                    r[i] = (r[i] << 1) | carry
                    carry = next
                }
                if cmp(r, m5) >= 0 { r = sub(r, m5).0 }
            }
        }
        return Array(r[0..<4])
    }
}

// MARK: - The P-256 field, in Montgomery form

enum Fp {
    static let p = BigOps.fromHex("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff")
    static let n0: UInt64 = {
        var inv: UInt64 = 1
        for _ in 0..<6 { inv = inv &* (2 &- p[0] &* inv) }
        return 0 &- inv
    }()
    /// R^2 mod p, with R = 2^256.
    static let r2: U256 = {
        var x = BigOps.sub(BigOps.zero, p).0 // 2^256 - p = R mod p
        for _ in 0..<256 { x = Fp.add(x, x) }
        return x
    }()
    static let one: U256 = Fp.toMont([1, 0, 0, 0])
    static let zero: U256 = BigOps.zero

    static func add(_ a: U256, _ b: U256) -> U256 {
        let (s, carry) = BigOps.add(a, b)
        if carry != 0 || BigOps.cmp(s, p) >= 0 { return BigOps.sub(s, p).0 }
        return s
    }

    static func sub(_ a: U256, _ b: U256) -> U256 {
        let (d, borrow) = BigOps.sub(a, b)
        if borrow != 0 { return BigOps.add(d, p).0 }
        return d
    }

    /// Montgomery multiplication (CIOS): a·b·R⁻¹ mod p.
    static func mul(_ a: U256, _ b: U256) -> U256 {
        var t: [UInt64] = [0, 0, 0, 0, 0, 0]
        for i in 0..<4 {
            var c: UInt64 = 0
            for j in 0..<4 {
                let (hi, lo) = a[j].multipliedFullWidth(by: b[i])
                let (s1, o1) = t[j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(c)
                t[j] = s2
                c = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            let (s4, o4) = t[4].addingReportingOverflow(c)
            t[4] = s4
            t[5] = o4 ? 1 : 0

            let m = t[0] &* n0
            let (hi0, lo0) = m.multipliedFullWidth(by: p[0])
            let (_, oz) = t[0].addingReportingOverflow(lo0)
            c = hi0 &+ (oz ? 1 : 0)
            for j in 1..<4 {
                let (hi, lo) = m.multipliedFullWidth(by: p[j])
                let (s1, o1) = t[j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(c)
                t[j - 1] = s2
                c = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            let (s3, o3) = t[4].addingReportingOverflow(c)
            t[3] = s3
            t[4] = t[5] &+ (o3 ? 1 : 0)
            t[5] = 0
        }
        let result = Array(t[0..<4])
        if t[4] != 0 || BigOps.cmp(result, p) >= 0 { return BigOps.sub(result, p).0 }
        return result
    }

    static func sqr(_ a: U256) -> U256 { mul(a, a) }
    static func toMont(_ a: U256) -> U256 { mul(a, r2) }
    static func fromMont(_ a: U256) -> U256 { mul(a, [1, 0, 0, 0]) }

    static func pow(_ a: U256, _ e: U256) -> U256 {
        var result = one
        for i in stride(from: 255, through: 0, by: -1) {
            result = sqr(result)
            if BigOps.bit(e, i) { result = mul(result, a) }
        }
        return result
    }

    static func inv(_ a: U256) -> U256 { pow(a, BigOps.sub(p, [2, 0, 0, 0]).0) }

    /// (p + 1) / 4: square roots, since p ≡ 3 (mod 4).
    static let sqrtExp: U256 = {
        var e = BigOps.add(p, [1, 0, 0, 0]).0
        for i in 0..<4 {
            let next: UInt64 = i < 3 ? e[i + 1] : 0
            e[i] = (e[i] >> 2) | (next << 62)
        }
        return e
    }()
}

// MARK: - P-256 points (Jacobian coordinates, Montgomery form)

enum CurveError: Error { case invalidPoint, infinity }

struct Curve256 {
    var x: U256
    var y: U256
    var z: U256

    static let order = BigOps.fromHex("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")
    static let b = Fp.toMont(BigOps.fromHex("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b"))
    static let infinity = Curve256(x: Fp.one, y: Fp.one, z: Fp.zero)
    static let generator = try! decode(hex(
        "046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296"
            + "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5"
    ))

    var isInfinity: Bool { BigOps.isZero(z) }

    static func hex(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        var chars = Array(s)
        if chars.count % 2 == 1 { chars.insert("0", at: 0) }
        var i = 0
        while i < chars.count {
            out.append(UInt8(String(chars[i..<(i + 2)]), radix: 16) ?? 0)
            i += 2
        }
        return out
    }

    /// y² = x³ − 3x + b
    private static func rhs(_ x: U256) -> U256 {
        let x3 = Fp.mul(Fp.sqr(x), x)
        let threeX = Fp.add(Fp.add(x, x), x)
        return Fp.add(Fp.sub(x3, threeX), b)
    }

    /// SEC1 decoding (uncompressed 04‖x‖y or compressed 02/03‖x); checks the point is on the curve.
    static func decode(_ bytes: [UInt8]) throws -> Curve256 {
        if bytes.count == 65, bytes[0] == 4 {
            let xr = BigOps.fromBE(Array(bytes[1..<33]))
            let yr = BigOps.fromBE(Array(bytes[33..<65]))
            guard BigOps.cmp(xr, Fp.p) < 0, BigOps.cmp(yr, Fp.p) < 0 else { throw CurveError.invalidPoint }
            let x = Fp.toMont(xr), y = Fp.toMont(yr)
            guard Fp.sqr(y) == rhs(x) else { throw CurveError.invalidPoint }
            return Curve256(x: x, y: y, z: Fp.one)
        }
        if bytes.count == 33, bytes[0] == 2 || bytes[0] == 3 {
            let xr = BigOps.fromBE(Array(bytes[1..<33]))
            guard BigOps.cmp(xr, Fp.p) < 0 else { throw CurveError.invalidPoint }
            let x = Fp.toMont(xr)
            let r = rhs(x)
            var y = Fp.pow(r, Fp.sqrtExp)
            guard Fp.sqr(y) == r else { throw CurveError.invalidPoint }
            if (Fp.fromMont(y)[0] & 1) != UInt64(bytes[0] & 1) { y = Fp.sub(Fp.zero, y) }
            return Curve256(x: x, y: y, z: Fp.one)
        }
        throw CurveError.invalidPoint
    }

    /// Uncompressed SEC1 encoding.
    func encode() throws -> [UInt8] {
        guard !isInfinity else { throw CurveError.infinity }
        let zi = Fp.inv(z)
        let zi2 = Fp.sqr(zi)
        let ax = Fp.fromMont(Fp.mul(x, zi2))
        let ay = Fp.fromMont(Fp.mul(y, Fp.mul(zi2, zi)))
        return [4] + BigOps.toBE(ax) + BigOps.toBE(ay)
    }

    func negated() -> Curve256 {
        isInfinity ? self : Curve256(x: x, y: Fp.sub(Fp.zero, y), z: z)
    }

    func doubled() -> Curve256 {
        if isInfinity { return self }
        let delta = Fp.sqr(z)
        let gamma = Fp.sqr(y)
        let beta = Fp.mul(x, gamma)
        var alpha = Fp.mul(Fp.sub(x, delta), Fp.add(x, delta))
        alpha = Fp.add(Fp.add(alpha, alpha), alpha)
        let beta2 = Fp.add(beta, beta)
        let beta4 = Fp.add(beta2, beta2)
        let beta8 = Fp.add(beta4, beta4)
        let x3 = Fp.sub(Fp.sqr(alpha), beta8)
        let yz = Fp.add(y, z)
        let z3 = Fp.sub(Fp.sub(Fp.sqr(yz), gamma), delta)
        let gammaSq = Fp.sqr(gamma)
        let twoGammaSq = Fp.add(gammaSq, gammaSq)
        let fourGammaSq = Fp.add(twoGammaSq, twoGammaSq)
        let eightGammaSq = Fp.add(fourGammaSq, fourGammaSq)
        let y3 = Fp.sub(Fp.mul(alpha, Fp.sub(beta4, x3)), eightGammaSq)
        return Curve256(x: x3, y: y3, z: z3)
    }

    static func + (p1: Curve256, p2: Curve256) -> Curve256 {
        if p1.isInfinity { return p2 }
        if p2.isInfinity { return p1 }
        let z1z1 = Fp.sqr(p1.z)
        let z2z2 = Fp.sqr(p2.z)
        let u1 = Fp.mul(p1.x, z2z2)
        let u2 = Fp.mul(p2.x, z1z1)
        let s1 = Fp.mul(Fp.mul(p1.y, p2.z), z2z2)
        let s2 = Fp.mul(Fp.mul(p2.y, p1.z), z1z1)
        let h = Fp.sub(u2, u1)
        let sDiff = Fp.sub(s2, s1)
        if BigOps.isZero(h) {
            return BigOps.isZero(sDiff) ? p1.doubled() : infinity
        }
        let r = Fp.add(sDiff, sDiff)
        let h2 = Fp.add(h, h)
        let i = Fp.sqr(h2)
        let j = Fp.mul(h, i)
        let v = Fp.mul(u1, i)
        let x3 = Fp.sub(Fp.sub(Fp.sqr(r), j), Fp.add(v, v))
        let s1j = Fp.mul(s1, j)
        let y3 = Fp.sub(Fp.mul(r, Fp.sub(v, x3)), Fp.add(s1j, s1j))
        let zs = Fp.add(p1.z, p2.z)
        let z3 = Fp.mul(Fp.sub(Fp.sub(Fp.sqr(zs), z1z1), z2z2), h)
        return Curve256(x: x3, y: y3, z: z3)
    }

    static func * (k: U256, point: Curve256) -> Curve256 {
        var r = infinity
        for i in stride(from: 255, through: 0, by: -1) {
            r = r.doubled()
            if BigOps.bit(k, i) { r = r + point }
        }
        return r
    }
}

// MARK: - Hashes and KDFs

enum TPKDF {
    static func sha256(_ d: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: d)) }

    static func hmac(_ key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    static func hkdf(_ ikm: [UInt8], length: Int, info: String, salt: String? = nil) -> [UInt8] {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: Data((salt ?? "").utf8),
            info: Data(info.utf8),
            outputByteCount: length
        )
        return key.withUnsafeBytes { Array($0) }
    }

    static func pbkdf2(_ password: [UInt8], salt: [UInt8], iterations: Int, length: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: length)
        let status = password.withUnsafeBufferPointer { pw in
            pw.withMemoryRebound(to: Int8.self) { pwChars in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwChars.baseAddress, password.count,
                    salt, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &out, length
                )
            }
        }
        precondition(status == kCCSuccess)
        return out
    }

    static func sha1Hex(_ s: String) -> String {
        Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func md5Hex(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - SPAKE2+

enum SPAKE2Plus {
    static let m = try! Curve256.decode(Curve256.hex("02886e2f97ace46e55ba9dd7242579f2993b64e16ef3dcab95afd497333d8fa12f"))
    static let n = try! Curve256.decode(Curve256.hex("03d8bbd6c639c62937b04d997f38c3770719c629d7014d49a24b4f98baa1292b49"))

    struct Output {
        var userShare: [UInt8]
        var userConfirm: [UInt8]
        var expectedDevConfirm: [UInt8]
        var sharedKey: [UInt8]
        var z: [UInt8]
        var v: [UInt8]
        var kMain: [UInt8]
    }

    /// w0 and w1 from PBKDF2-HMAC-SHA256 of the encoded password (80 bytes, two halves mod the order).
    static func w0w1(credential: [UInt8], salt: [UInt8], iterations: Int) -> (U256, U256) {
        let d = TPKDF.pbkdf2(credential, salt: salt, iterations: iterations, length: 80)
        return (BigOps.mod(Array(d[0..<40]), Curve256.order), BigOps.mod(Array(d[40..<80]), Curve256.order))
    }

    static func randomScalar() -> U256 {
        while true {
            var bytes = [UInt8](repeating: 0, count: 40)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            let x = BigOps.mod(bytes, Curve256.order)
            if !BigOps.isZero(x) { return x }
        }
    }

    /// The prover (client) side. `devShare` is the verifier's share (Y in RFC 9383).
    static func prove(w0: U256, w1: U256, x: U256, devShare: [UInt8], context: [UInt8],
                      idProver: [UInt8] = [], idVerifier: [UInt8] = []) throws -> Output {
        let devPoint = try Curve256.decode(devShare)
        let devBytes = try devPoint.encode()
        let userShare = try (x * Curve256.generator + w0 * m).encode()
        let t = devPoint + (w0 * n).negated()
        let z = try (x * t).encode()
        let v = try (w1 * t).encode()
        var transcript: [UInt8] = []
        for part in [context, idProver, idVerifier, try m.encode(), try n.encode(), userShare, devBytes, z, v, BigOps.toBE(w0)] {
            var len = UInt64(part.count).littleEndian
            transcript += withUnsafeBytes(of: &len) { Array($0) }
            transcript += part
        }
        let kMain = TPKDF.sha256(transcript)
        let confirmation = TPKDF.hkdf(kMain, length: 64, info: "ConfirmationKeys")
        let shared = TPKDF.hkdf(kMain, length: 32, info: "SharedKey")
        return Output(
            userShare: userShare,
            userConfirm: TPKDF.hmac(Array(confirmation[0..<32]), devBytes),
            expectedDevConfirm: TPKDF.hmac(Array(confirmation[32..<64]), userShare),
            sharedKey: shared,
            z: z,
            v: v,
            kMain: kMain
        )
    }
}

// MARK: - AES-128-CCM (12-byte nonce, 16-byte tag, no associated data)

enum AESCCM {
    private static func ecb(_ key: [UInt8]) -> CCCryptorRef? {
        var ref: CCCryptorRef?
        let status = CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                                     key, key.count, nil, &ref)
        return status == kCCSuccess ? ref : nil
    }

    private static func block(_ c: CCCryptorRef, _ input: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        var moved = 0
        _ = CCCryptorUpdate(c, input, 16, &out, 16, &moved)
        return out
    }

    private static func counter(_ nonce: [UInt8], _ i: Int) -> [UInt8] {
        [2] + nonce + [UInt8((i >> 16) & 0xFF), UInt8((i >> 8) & 0xFF), UInt8(i & 0xFF)]
    }

    private static func mac(_ c: CCCryptorRef, _ nonce: [UInt8], _ plain: [UInt8]) -> [UInt8] {
        let len = plain.count
        let b0: [UInt8] = [0x3A] + nonce + [UInt8((len >> 16) & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)]
        var x = block(c, b0)
        var offset = 0
        while offset < len {
            var chunk = Array(plain[offset..<min(offset + 16, len)])
            chunk += [UInt8](repeating: 0, count: 16 - chunk.count)
            for k in 0..<16 { x[k] ^= chunk[k] }
            x = block(c, x)
            offset += 16
        }
        return x
    }

    private static func ctr(_ c: CCCryptorRef, _ nonce: [UInt8], _ input: [UInt8]) -> [UInt8] {
        var out = input
        var offset = 0
        var i = 1
        while offset < input.count {
            let s = block(c, counter(nonce, i))
            for k in 0..<min(16, input.count - offset) { out[offset + k] ^= s[k] }
            offset += 16
            i += 1
        }
        return out
    }

    static func seal(key: [UInt8], nonce: [UInt8], plaintext: [UInt8]) -> [UInt8]? {
        guard nonce.count == 12, let c = ecb(key) else { return nil }
        defer { CCCryptorRelease(c) }
        let t = mac(c, nonce, plaintext)
        let s0 = block(c, counter(nonce, 0))
        let tag = (0..<16).map { t[$0] ^ s0[$0] }
        return ctr(c, nonce, plaintext) + tag
    }

    static func open(key: [UInt8], nonce: [UInt8], sealed: [UInt8]) -> [UInt8]? {
        guard nonce.count == 12, sealed.count >= 16, let c = ecb(key) else { return nil }
        defer { CCCryptorRelease(c) }
        let body = Array(sealed[0..<(sealed.count - 16)])
        let tag = Array(sealed[(sealed.count - 16)...])
        let plain = ctr(c, nonce, body)
        let t = mac(c, nonce, plain)
        let s0 = block(c, counter(nonce, 0))
        var diff: UInt8 = 0
        for k in 0..<16 { diff |= (t[k] ^ s0[k]) ^ tag[k] }
        return diff == 0 ? plain : nil
    }
}

// MARK: - The TPAP session cipher

/// Requests are `seq (4 bytes BE) ‖ AES-128-CCM(nonce = baseNonce[0..<8] ‖ seq)`, seq +1 per request.
struct TPAPCipher {
    let key: [UInt8]
    let baseNonce: [UInt8]

    init(sharedKey: [UInt8]) {
        key = TPKDF.hkdf(sharedKey, length: 16, info: "tp-kdf-info-aes128-key", salt: "tp-kdf-salt-aes128-key")
        baseNonce = TPKDF.hkdf(sharedKey, length: 12, info: "tp-kdf-info-aes128-iv", salt: "tp-kdf-salt-aes128-iv")
    }

    func nonce(_ seq: UInt32) -> [UInt8] {
        Array(baseNonce[0..<8]) + [UInt8(seq >> 24), UInt8((seq >> 16) & 0xFF), UInt8((seq >> 8) & 0xFF), UInt8(seq & 0xFF)]
    }

    func encrypt(_ plain: [UInt8], seq: UInt32) -> [UInt8]? {
        guard let sealed = AESCCM.seal(key: key, nonce: nonce(seq), plaintext: plain) else { return nil }
        return [UInt8(seq >> 24), UInt8((seq >> 16) & 0xFF), UInt8((seq >> 8) & 0xFF), UInt8(seq & 0xFF)] + sealed
    }

    func decrypt(_ data: [UInt8]) -> [UInt8]? {
        guard data.count >= 20 else { return nil }
        let seq = data[0..<4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return AESCCM.open(key: key, nonce: nonce(seq), sealed: Array(data[4...]))
    }
}
