import CryptoKit
import Foundation
import Security

/// SHA-512 crypt (`$6$`), the password hash Linux installers take for a new user
/// (https://www.akkadia.org/drepper/SHA-crypt.txt). The password itself is never stored.
enum SHA512Crypt {
    struct BadSetting: Error {}

    static let alphabet = Array("./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let defaultRounds = 5000

    /// A hash with a fresh random 16-character salt and the default 5000 rounds.
    static func hash(_ password: String) throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw BadSetting() }
        let salt = String(bytes.map { alphabet[Int($0) % alphabet.count] })
        return try hash(password, setting: "$6$" + salt)
    }

    /// `setting` is `$6$<salt>` or `$6$rounds=<n>$<salt>` (the salt is cut to 16 characters,
    /// rounds are kept between 1000 and 999999999, as the specification says).
    static func hash(_ password: String, setting: String) throws -> String {
        guard setting.hasPrefix("$6$") else { throw BadSetting() }
        var rest = Substring(setting.dropFirst(3))
        var rounds = defaultRounds
        var roundsGiven = false
        if rest.hasPrefix("rounds=") {
            guard let end = rest.firstIndex(of: "$"), let value = Int(rest[rest.index(rest.startIndex, offsetBy: 7)..<end]) else {
                throw BadSetting()
            }
            rounds = min(max(value, 1000), 999_999_999)
            roundsGiven = true
            rest = rest[rest.index(after: end)...]
        }
        if rest.hasSuffix("$") { rest = rest.dropLast() }
        guard !rest.contains("$"), !rest.contains(":"), !rest.contains("\n") else { throw BadSetting() }
        let salt = Array(String(rest.prefix(16)).utf8)
        let key = Array(password.utf8)

        func sha(_ parts: [UInt8]...) -> [UInt8] {
            var hasher = SHA512()
            for part in parts { hasher.update(data: part) }
            return Array(hasher.finalize())
        }

        let digestB = sha(key, salt, key)
        var contextA = key + salt
        var remaining = key.count
        while remaining > 64 { contextA += digestB; remaining -= 64 }
        contextA += digestB.prefix(remaining)
        var length = key.count
        while length > 0 {
            contextA += (length & 1) != 0 ? digestB : key
            length >>= 1
        }
        var digestA = sha(contextA)

        var pBytes = [UInt8]()
        do {
            var hasher = SHA512()
            for _ in 0..<key.count { hasher.update(data: key) }
            let dp = Array(hasher.finalize())
            while pBytes.count < key.count { pBytes += dp }
            pBytes = Array(pBytes.prefix(key.count))
        }
        var sBytes = [UInt8]()
        do {
            var hasher = SHA512()
            for _ in 0..<(16 + Int(digestA[0])) { hasher.update(data: salt) }
            let ds = Array(hasher.finalize())
            while sBytes.count < salt.count { sBytes += ds }
            sBytes = Array(sBytes.prefix(salt.count))
        }

        for round in 0..<rounds {
            var hasher = SHA512()
            hasher.update(data: round & 1 != 0 ? pBytes : digestA)
            if round % 3 != 0 { hasher.update(data: sBytes) }
            if round % 7 != 0 { hasher.update(data: pBytes) }
            hasher.update(data: round & 1 != 0 ? digestA : pBytes)
            digestA = Array(hasher.finalize())
        }

        let order: [(Int, Int, Int)] = [
            (0, 21, 42), (22, 43, 1), (44, 2, 23), (3, 24, 45), (25, 46, 4), (47, 5, 26), (6, 27, 48),
            (28, 49, 7), (50, 8, 29), (9, 30, 51), (31, 52, 10), (53, 11, 32), (12, 33, 54), (34, 55, 13),
            (56, 14, 35), (15, 36, 57), (37, 58, 16), (59, 17, 38), (18, 39, 60), (40, 61, 19), (62, 20, 41)
        ]
        var encoded = ""
        func append(_ b2: UInt8, _ b1: UInt8, _ b0: UInt8, count: Int) {
            var value = (UInt32(b2) << 16) | (UInt32(b1) << 8) | UInt32(b0)
            for _ in 0..<count {
                encoded.append(alphabet[Int(value & 0x3f)])
                value >>= 6
            }
        }
        for (a, b, c) in order { append(digestA[a], digestA[b], digestA[c], count: 4) }
        append(0, 0, digestA[63], count: 2)

        let roundsPart = roundsGiven ? "rounds=\(rounds)$" : ""
        return "$6$" + roundsPart + String(decoding: salt, as: UTF8.self) + "$" + encoded
    }
}
