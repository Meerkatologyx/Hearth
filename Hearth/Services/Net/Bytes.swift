import Foundation
import CryptoKit
import CommonCrypto

extension Data {
    init(randomBytes count: Int) {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count { bytes[i] = UInt8.random(in: 0...255) }
        self.init(bytes)
    }

    var sha256: Data { Data(SHA256.hash(data: self)) }
    var sha1: Data { Data(Insecure.SHA1.hash(data: self)) }
    var md5: Data { Data(Insecure.MD5.hash(data: self)) }

    static func u32BE(_ v: UInt32) -> Data {
        Data([
            UInt8(truncatingIfNeeded: v >> 24),
            UInt8(truncatingIfNeeded: v >> 16),
            UInt8(truncatingIfNeeded: v >> 8),
            UInt8(truncatingIfNeeded: v),
        ])
    }

    static func u32LE(_ v: UInt32) -> Data {
        Data([
            UInt8(truncatingIfNeeded: v),
            UInt8(truncatingIfNeeded: v >> 8),
            UInt8(truncatingIfNeeded: v >> 16),
            UInt8(truncatingIfNeeded: v >> 24),
        ])
    }
}

enum AESCBC {
    static func encrypt(_ input: Data, key: Data, iv: Data) throws -> Data {
        try crypt(CCOperation(kCCEncrypt), input, key, iv)
    }

    static func decrypt(_ input: Data, key: Data, iv: Data) throws -> Data {
        try crypt(CCOperation(kCCDecrypt), input, key, iv)
    }

    private static func crypt(_ op: CCOperation, _ input: Data, _ key: Data, _ iv: Data) throws -> Data {
        let keyBytes = [UInt8](key)
        let ivBytes = [UInt8](iv)
        let inBytes = [UInt8](input)
        let outCount = inBytes.count + kCCBlockSizeAES128
        var out = [UInt8](repeating: 0, count: outCount)
        var moved = 0
        let status = CCCrypt(
            op,
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            keyBytes, keyBytes.count,
            ivBytes,
            inBytes, inBytes.count,
            &out, outCount,
            &moved
        )
        guard status == CCCryptorStatus(kCCSuccess) else {
            throw NetError.badResponse("Encryption failed (\(status)).")
        }
        return Data(out.prefix(moved))
    }
}

enum LocalNetwork {
    /// The phone's IPv4 address on Wi-Fi, if any.
    static func wifiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let ok = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard ok == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if name == "en0" { return ip }
            if name.hasPrefix("en"), !ip.hasPrefix("169.254"), fallback == nil { fallback = ip }
        }
        return fallback
    }
}
