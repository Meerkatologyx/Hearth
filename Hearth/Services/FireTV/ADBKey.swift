import Foundation
import Security

enum ADBKeyError: LocalizedError {
    case keygen(String)
    case format

    var errorDescription: String? {
        switch self {
        case .keygen(let s): return "Couldn't create the remote's pairing key (\(s))."
        case .format: return "The remote's pairing key is invalid."
        }
    }
}

/// The RSA key this phone uses to authenticate to Fire TV over ADB, plus the
/// Android-specific public-key blob the TV stores when you tap "Allow".
enum ADBKey {
    private static let cached: Result<SecKey, Error> = Result { try loadOrCreate() }

    static func shared() throws -> SecKey { try cached.get() }

    private static var fileURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "Hearth", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "adbkey.der")
    }

    private static func loadOrCreate() throws -> SecKey {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        if let data = try? Data(contentsOf: fileURL),
           let key = SecKeyCreateWithData(data as CFData, attrs as CFDictionary, nil) {
            return key
        }
        var error: Unmanaged<CFError>?
        let params: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        guard let key = SecKeyCreateRandomKey(params as CFDictionary, &error) else {
            throw ADBKeyError.keygen(error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown")
        }
        if let data = SecKeyCopyExternalRepresentation(key, &error) as Data? {
            try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return key
    }

    /// ADB AUTH: the 20-byte token is signed as if it were a SHA-1 digest.
    static func sign(_ token: Data, key: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(key, .rsaSignatureDigestPKCS1v15SHA1, token as CFData, &error) as Data? else {
            throw ADBKeyError.keygen(error.map { String(describing: $0.takeRetainedValue()) } ?? "sign")
        }
        return sig
    }

    /// Android's RSAPublicKey struct (len, n0inv, n[], rr[], exponent), base64'd, plus a name.
    static func publicKeyBlob(_ key: SecKey) throws -> Data {
        guard let pub = SecKeyCopyPublicKey(key) else { throw ADBKeyError.format }
        var n = try modulus(of: pub)
        guard n.count <= 256 else { throw ADBKeyError.format }
        n = [UInt8](repeating: 0, count: 256 - n.count) + n

        var words = [UInt32](repeating: 0, count: 64)
        for k in 0..<64 {
            let o = 256 - 4 * (k + 1)
            let b0 = UInt32(n[o]) << 24
            let b1 = UInt32(n[o + 1]) << 16
            let b2 = UInt32(n[o + 2]) << 8
            let b3 = UInt32(n[o + 3])
            words[k] = b0 | b1 | b2 | b3
        }

        // n0inv = -1 / n[0] mod 2^32 (Newton iteration)
        var x: UInt32 = 1
        for _ in 0..<6 { x = x &* (2 &- words[0] &* x) }
        let n0inv = 0 &- x

        // rr = 2^4096 mod n
        var r = [UInt32](repeating: 0, count: 65)
        r[0] = 1
        var nExt = words
        nExt.append(0)
        for _ in 0..<4096 {
            var carry: UInt32 = 0
            for k in 0..<65 {
                let v = r[k]
                r[k] = (v << 1) | carry
                carry = v >> 31
            }
            if !lessThan(r, nExt) { subtract(&r, nExt) }
        }

        var blob = Data()
        blob.append(Data.u32LE(64))
        blob.append(Data.u32LE(n0inv))
        for w in words { blob.append(Data.u32LE(w)) }
        for k in 0..<64 { blob.append(Data.u32LE(r[k])) }
        blob.append(Data.u32LE(65537))

        var out = Data(blob.base64EncodedString().utf8)
        out.append(Data(" hearth@iphone\0".utf8))
        return out
    }

    private static func lessThan(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        var k = a.count - 1
        while k >= 0 {
            if a[k] != b[k] { return a[k] < b[k] }
            k -= 1
        }
        return false
    }

    private static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: Int64 = 0
        for k in 0..<a.count {
            var d = Int64(a[k]) - Int64(b[k]) - borrow
            if d < 0 {
                d += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            a[k] = UInt32(truncatingIfNeeded: d)
        }
    }

    /// Pulls the modulus out of a PKCS#1 RSAPublicKey DER blob.
    private static func modulus(of publicKey: SecKey) throws -> [UInt8] {
        var error: Unmanaged<CFError>?
        guard let data = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else { throw ADBKeyError.format }
        let b = [UInt8](data)
        var i = 0
        func readLength() throws -> Int {
            guard i < b.count else { throw ADBKeyError.format }
            let first = Int(b[i])
            i += 1
            if first < 0x80 { return first }
            var length = 0
            for _ in 0..<(first & 0x7f) {
                guard i < b.count else { throw ADBKeyError.format }
                length = (length << 8) | Int(b[i])
                i += 1
            }
            return length
        }
        guard b.count > 4, b[i] == 0x30 else { throw ADBKeyError.format }
        i += 1
        _ = try readLength()
        guard b[i] == 0x02 else { throw ADBKeyError.format }
        i += 1
        let nLength = try readLength()
        guard i + nLength <= b.count else { throw ADBKeyError.format }
        var n = Array(b[i..<(i + nLength)])
        while n.first == 0 { n.removeFirst() }
        return n
    }
}
