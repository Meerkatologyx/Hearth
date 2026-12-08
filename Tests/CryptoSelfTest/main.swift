// Checks Hearth's TPAP crypto (Hearth/Services/TPLink/TPAPCrypto.swift) against known answers.
// Run on macOS (CI does this before building the app):
//   swiftc -O Hearth/Services/TPLink/TPAPCrypto.swift Tests/CryptoSelfTest/main.swift -o selftest && ./selftest
import Foundation
import CryptoKit

var failures = 0

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
func bytes(_ s: String) -> [UInt8] { Curve256.hex(s.replacingOccurrences(of: " ", with: "").lowercased()) }

func check(_ name: String, _ got: [UInt8], _ want: String) {
    let w = want.replacingOccurrences(of: " ", with: "").lowercased()
    if hex(got) == w {
        print("PASS \(name)")
    } else {
        print("FAIL \(name)\n  got  \(hex(got))\n  want \(w)")
        failures += 1
    }
}

func check(_ name: String, _ ok: Bool) {
    print(ok ? "PASS \(name)" : "FAIL \(name)")
    if !ok { failures += 1 }
}

// --- KDFs (reference values from .NET's HKDF / PBKDF2)
check("hkdf session key", TPKDF.hkdf(Array(0..<32), length: 16, info: "tp-kdf-info-aes128-key", salt: "tp-kdf-salt-aes128-key"),
      "1F477A8C3D031511DCFD57AA01895887")
let pb = TPKDF.pbkdf2(Array("5baa61e4c9b93f3f0682250b6cf8331b7ee68fd8".utf8), salt: Array(0..<16), iterations: 3000, length: 80)
check("pbkdf2", pb, "F23508066AA01412A655DC42B119D5DA82181EDEC501AE3FFD2FDBE61941331D2F0C04AE8782FD24B96BF7C509127529B089A6794FFA120235F9AC404FA169463E263BDC3D6A2818D9DCDF91E81D6B62")
let (tw0, tw1) = SPAKE2Plus.w0w1(credential: Array("5baa61e4c9b93f3f0682250b6cf8331b7ee68fd8".utf8), salt: Array(0..<16), iterations: 3000)
check("w0 mod n", BigOps.toBE(tw0), "10F5F0545444B9C1C193AC2F6D4853A27E284AA7C10801FFFD24B6EAE15A7C3B")
check("w1 mod n", BigOps.toBE(tw1), "B99C1BA18D7BA51466930D7F04AA25E57EBD6285AFF3A39A4F34E268B0548E14")
check("sha1 hex", TPKDF.sha1Hex("password") == "5baa61e4c9b93f3f0682250b6cf8331b7ee68fd8")

// --- AES-128-CCM (reference from .NET AesCcm)
let ccmKey = bytes("030A11181F262D343B424950575E656C")
let ccmNonce = bytes("A0A1A2A3A4A5A6A7A8A9AAAB")
let ccmPlain = bytes("7B226D6574686F64223A226765745F6465766963655F696E666F222C2278223A31323334357D")
let sealed = AESCCM.seal(key: ccmKey, nonce: ccmNonce, plaintext: ccmPlain) ?? []
check("aes-ccm seal", sealed, "6E828D12605D9BE970D670991B890DF1233ECF3CBAC2C67F5CC679F43912B120A4251E6EB0FC6E79D612C124F7704550D7C8B55CE627")
check("aes-ccm open", AESCCM.open(key: ccmKey, nonce: ccmNonce, sealed: sealed) == ccmPlain)
var tampered = sealed
tampered[3] ^= 1
check("aes-ccm rejects tampering", AESCCM.open(key: ccmKey, nonce: ccmNonce, sealed: tampered) == nil)
let cipher = TPAPCipher(sharedKey: Array(0..<32))
let msg = Array("{\"method\":\"get_device_info\"}".utf8)
check("tpap cipher round trip", cipher.decrypt(cipher.encrypt(msg, seq: 0xDEADBEEF) ?? []) == msg)

// --- P-256 against CryptoKit
for i in 0..<4 {
    let x = SPAKE2Plus.randomScalar()
    let mine = (try? (x * Curve256.generator).encode()) ?? []
    let theirs = (try? P256.Signing.PrivateKey(rawRepresentation: BigOps.toBE(x)))?.publicKey.x963Representation
    check("x·G matches CryptoKit #\(i)", theirs.map { Array($0) } == mine)

    // An arbitrary point: compare the x coordinate of a·(b·G) with CryptoKit's ECDH.
    let a = SPAKE2Plus.randomScalar(), b = SPAKE2Plus.randomScalar()
    let bG = b * Curve256.generator
    let mineAB = (try? (a * bG).encode()) ?? []
    let keyA = try! P256.KeyAgreement.PrivateKey(rawRepresentation: BigOps.toBE(a))
    let pubB = try! P256.KeyAgreement.PublicKey(x963Representation: (try? bG.encode()) ?? [])
    let secret = try! keyA.sharedSecretFromKeyAgreement(with: pubB).withUnsafeBytes { Array($0) }
    check("a·(b·G) matches CryptoKit ECDH #\(i)", mineAB.count == 65 && Array(mineAB[1..<33]) == secret)
}
// P + (−P) = ∞, 2P = P + P
let p1 = SPAKE2Plus.randomScalar() * Curve256.generator
check("P + (−P) is infinity", (p1 + p1.negated()).isInfinity)
check("P + P equals 2P", (try? (p1 + p1).encode()) == (try? p1.doubled().encode()))
// Compressed decoding (M and N are compressed in RFC 9383)
check("M decodes", (try? SPAKE2Plus.m.encode())?.count == 65)

// --- RFC 9383 Appendix C, P256-SHA256-HKDF-SHA256-HMAC-SHA256
let ctx = Array("SPAKE2+-P256-SHA256-HKDF-SHA256-HMAC-SHA256 Test Vectors".utf8)
let w0 = BigOps.fromHex("bb8e1bbcf3c48f62c08db243652ae55d3e5586053fca77102994f23ad95491b3")
let w1 = BigOps.fromHex("7e945f34d78785b8a3ef44d0df5a1a97d6b3b460409a345ca7830387a74b1dba")
let x = BigOps.fromHex("d1232c8e8693d02368976c174e2088851b8365d0d79a9eee709c6a05a2fad539")
let shareV = bytes("04c0f65da0d11927bdf5d560c69e1d7d939a05b0e88291887d679fcadea75810fb5cc1ca7494db39e82ff2f50665255d76173e09986ab46742c798a9a68437b048")
do {
    let out = try SPAKE2Plus.prove(w0: w0, w1: w1, x: x, devShare: shareV, context: ctx,
                                   idProver: Array("client".utf8), idVerifier: Array("server".utf8))
    check("rfc shareP", out.userShare, "04ef3bd051bf78a2234ec0df197f7828060fe9856503579bb1733009042c15c0c1de127727f418b5966afadfdd95a6e4591d171056b333dab97a79c7193e341727")
    check("rfc Z", out.z, "04bbfce7dd7f277819c8da21544afb7964705569bdf12fb92aa388059408d50091a0c5f1d3127f56813b5337f9e4e67e2ca633117a4fbd559946ab474356c41839")
    check("rfc V", out.v, "0458bf27c6bca011c9ce1930e8984a797a3419797b936629a5a937cf2f11c8b9514b82b993da8a46e664f23db7c01edc87faa530db01c2ee405230b18997f16b68")
    check("rfc K_main", out.kMain, "4c59e1ccf2cfb961aa31bd9434478a1089b56cd11542f53d3576fb6c2a438a29")
    check("rfc HMAC(K_confirmP, shareV)", out.userConfirm, "926cc713504b9b4d76c9162ded04b5493e89109f6d89462cd33adc46fda27527")
    check("rfc HMAC(K_confirmV, shareP)", out.expectedDevConfirm, "9747bcc4f8fe9f63defee53ac9b07876d907d55047e6ff2def2e7529089d3e68")
    check("rfc K_shared", out.sharedKey, "0c5f8ccd1413423a54f6c1fb26ff01534a87f893779c6e68666d772bfd91f3e7")
} catch {
    print("FAIL rfc vector threw \(error)")
    failures += 1
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
