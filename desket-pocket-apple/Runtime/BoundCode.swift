import Foundation

/// Reed-Solomon codec over GF(2^8) with primitive polynomial 0x11D (x^8 + x^4 + x^3 + x^2 + 1)
/// and generator roots alpha^0 .. alpha^(eccCount - 1), matching ZXing QR_CODE_FIELD_256
/// and desktop `bound-code.ts`.
nonisolated enum ReedSolomonGF256 {
    private static let primitive = 0x11D
    private static let tables: (exp: [Int], log: [Int]) = {
        var exp = [Int](repeating: 0, count: 512)
        var log = [Int](repeating: 0, count: 256)
        var x = 1
        for i in 0..<255 {
            exp[i] = x
            log[x] = i
            x <<= 1
            if x >= 256 { x ^= primitive }
        }
        for i in 255..<512 { exp[i] = exp[i - 255] }
        return (exp, log)
    }()

    static func mul(_ a: Int, _ b: Int) -> Int {
        if a == 0 || b == 0 { return 0 }
        return tables.exp[tables.log[a] + tables.log[b]]
    }

    static func inv(_ a: Int) -> Int {
        precondition(a != 0)
        return tables.exp[255 - tables.log[a]]
    }

    private static func polyMul(_ a: [Int], _ b: [Int]) -> [Int] {
        var out = [Int](repeating: 0, count: a.count + b.count - 1)
        for i in 0..<a.count where a[i] != 0 {
            for j in 0..<b.count where b[j] != 0 {
                out[i + j] ^= mul(a[i], b[j])
            }
        }
        return out
    }

    private static func polyEval(_ poly: [Int], at x: Int) -> Int {
        if x == 0 { return poly.last ?? 0 }
        var acc = 0
        for coeff in poly { acc = mul(acc, x) ^ coeff }
        return acc
    }

    private static func generator(_ eccCount: Int) -> [Int] {
        var g = [1]
        for i in 0..<eccCount {
            g = polyMul(g, [1, tables.exp[i]])
        }
        return g
    }

    static func encode(_ data: [UInt8], eccCount: Int) -> [UInt8] {
        let gen = generator(eccCount)
        var rem = [Int](repeating: 0, count: data.count + eccCount)
        for i in 0..<data.count { rem[i] = Int(data[i]) }
        for i in 0..<data.count {
            let coef = rem[i]
            if coef != 0 {
                for j in 1..<gen.count {
                    rem[i + j] ^= mul(gen[j], coef)
                }
            }
        }
        var out = data
        for i in data.count..<(data.count + eccCount) {
            out.append(UInt8(rem[i] & 0xFF))
        }
        return out
    }

    /// Decodes a systematic codeword in-place (returns corrected full codeword or nil if uncorrectable).
    static func decode(_ received: [UInt8], eccCount: Int) -> [UInt8]? {
        let n = received.count
        guard n > eccCount, n <= 255 else { return nil }
        let poly = received.map { Int($0) }
        var syndromes = [Int](repeating: 0, count: eccCount)
        var hasError = false
        for i in 0..<eccCount {
            let s = polyEval(poly, at: tables.exp[i])
            syndromes[i] = s
            if s != 0 { hasError = true }
        }
        if !hasError { return received }

        // Berlekamp-Massey algorithm (ascending degree: sigma[0] = 1)
        var sigma = [1]
        var prevSigma = [1]
        var l = 0
        var m = 1
        var b = 1
        for k in 0..<eccCount {
            var d = syndromes[k]
            if l > 0 {
                for i in 1...l where i < sigma.count {
                    d ^= mul(sigma[i], syndromes[k - i])
                }
            }
            if d == 0 {
                m += 1
            } else {
                let scale = mul(d, inv(b))
                let oldSigma = sigma
                let needed = max(sigma.count, prevSigma.count + m)
                if sigma.count < needed { sigma.append(contentsOf: repeatElement(0, count: needed - sigma.count)) }
                for i in 0..<prevSigma.count {
                    sigma[i + m] ^= mul(scale, prevSigma[i])
                }
                if 2 * l <= k {
                    l = k + 1 - l
                    prevSigma = oldSigma
                    b = d
                    m = 1
                } else {
                    m += 1
                }
            }
        }

        // Trim trailing zeros in ascending sigma
        while sigma.count > 1 && sigma.last == 0 { sigma.removeLast() }
        let errCount = sigma.count - 1
        guard errCount > 0, errCount * 2 <= eccCount else { return nil }

        // Chien search: find roots x_j^-1 of sigma(x) = 0 (positions from right: p = 0..n-1 => X = alpha^p)
        var errorLocs: [(posFromRight: Int, xInv: Int, x: Int)] = []
        for p in 0..<n {
            let x = tables.exp[p]
            let xInv = inv(x)
            var eval = 0
            var xPow = 1
            for coeff in sigma {
                eval ^= mul(coeff, xPow)
                xPow = mul(xPow, xInv)
            }
            if eval == 0 {
                errorLocs.append((p, xInv, x))
            }
        }
        guard errorLocs.count == errCount else { return nil }

        // Compute error evaluator polynomial omega(x) = (S(x) * sigma(x)) mod x^eccCount (ascending degree)
        var omega = [Int](repeating: 0, count: eccCount)
        for i in 0..<eccCount {
            var acc = 0
            for j in 0..<sigma.count where i - j >= 0 {
                acc ^= mul(sigma[j], syndromes[i - j])
            }
            omega[i] = acc
        }

        // Formal derivative sigma'(x) in GF(2^m): odd-indexed coefficients shifted down by 1
        var sigmaDeriv = [Int](repeating: 0, count: max(1, sigma.count - 1))
        for i in stride(from: 1, to: sigma.count, by: 2) {
            sigmaDeriv[i - 1] = sigma[i]
        }

        // Forney algorithm (b = 0 -> e_j = X_j * omega(X_j^-1) / sigma'(X_j^-1))
        var corrected = received
        for loc in errorLocs {
            var num = 0
            var xPow = 1
            for coeff in omega {
                num ^= mul(coeff, xPow)
                xPow = mul(xPow, loc.xInv)
            }
            var den = 0
            xPow = 1
            for coeff in sigmaDeriv {
                den ^= mul(coeff, xPow)
                xPow = mul(xPow, loc.xInv)
            }
            guard den != 0 else { return nil }
            let mag = mul(loc.x, mul(num, inv(den)))
            let idx = n - 1 - loc.posFromRight
            corrected[idx] ^= UInt8(mag & 0xFF)
        }

        // Final syndrome verification
        let checkPoly = corrected.map { Int($0) }
        for i in 0..<eccCount {
            if polyEval(checkPoly, at: tables.exp[i]) != 0 { return nil }
        }
        return corrected
    }
}

/// Desket Bound Code v1/v2/v3 binary encoder/decoder and optical 8-bit grayscale decoder
/// using conic fitting and concentric-ring projective homography (matching Android `DesketBoundCode`).
nonisolated enum BoundCode {
    struct Invite: Equatable, Sendable {
        let endpoints: [String]
        let fingerprint: String
        let token: String

        var raw: String {
            endpoints.joined(separator: ",") + "#" + fingerprint + "." + token
        }
    }

    static let totalBytes = 105
    static let totalBits = 840
    static let ringRadii: [Double] = (0..<10).map { Double(50 + $0 * 10) }
    static let ringSlots: [Int] = (0..<10).map { 48 + $0 * 8 }
    static let innerRadius = 36.0
    static let outerRadius = 158.0

    private static let dx8 = [1, 1, 0, -1, -1, -1, 0, 1]
    private static let dy8 = [0, 1, 1, 1, 0, -1, -1, -1]

    private static let sampleCoords: (x: [Double], y: [Double]) = {
        var sx = [Double](repeating: 0, count: totalBits)
        var sy = [Double](repeating: 0, count: totalBits)
        var bit = 0
        for ring in 0..<10 {
            let radius = 50.0 + Double(ring) * 10.0
            let slots = ringSlots[ring]
            for slot in 0..<slots {
                let angle = Double(slot) * 2.0 * .pi / Double(slots)
                sx[bit] = radius * cos(angle)
                sy[bit] = radius * sin(angle)
                bit += 1
            }
        }
        return (sx, sy)
    }()

    static func base64URLNoPad(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ text: String) -> Data? {
        guard text.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }

    struct ArcMark: Sendable {
        let radius: Double
        let startRad: Double
        let endRad: Double
    }

    private static func parseIPv4Endpoint(_ endpoint: String) -> ([UInt8], UInt16)? {
        guard let parsed = PocketNet.parseEndpoint(endpoint),
              let bytes = PocketNet.ipv4Bytes(parsed.host),
              let port = UInt16(exactly: parsed.port), port > 0
        else { return nil }
        return (bytes, port)
    }

    private static func isTailscaleIPv4(_ ip: [UInt8]) -> Bool {
        ip.count == 4 && ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127
            && !(ip[1] == 100 && (ip[2] == 0 || ip[2] == 100))
            && !(ip[1] == 115 && (ip[2] == 92 || ip[2] == 93))
    }

    static func encodeMarks(for raw: String) -> [ArcMark]? {
        guard let invite = parseInvite(raw) else { return nil }
        guard invite.endpoints.allSatisfy({ $0.hasPrefix("[") || parseIPv4Endpoint($0) != nil }) else { return nil }
        let ipv4 = invite.endpoints.compactMap(parseIPv4Endpoint)
        let fallbackPort = invite.endpoints.compactMap { PocketNet.parseEndpoint($0)?.port }.first.flatMap { UInt16(exactly: $0) }
        guard let primary = ipv4.first ?? fallbackPort.map({ ([UInt8(0), 0, 0, 0], $0) }) else { return nil }
        guard invite.endpoints.allSatisfy({ PocketNet.parseEndpoint($0)?.port == Int(primary.1) }) else { return nil }
        let samePort = ipv4.filter { $0.1 == primary.1 && $0.0 != primary.0 }
        let secondary = (!isTailscaleIPv4(primary.0)
            ? samePort.first(where: { isTailscaleIPv4($0.0) })
            : samePort.first(where: { !isTailscaleIPv4($0.0) })) ?? samePort.first
        let candidates = invite.endpoints.compactMap { endpoint -> [UInt8]? in
            guard let parsed = PocketNet.parseEndpoint(endpoint), parsed.port == Int(primary.1) else { return nil }
            return PocketNet.ipv6Bytes(parsed.host)
        }
        let ipv6 = candidates.first { ($0[0] & 0xe0) == 0x20 } ?? candidates.first
        guard let words = packV2(
            primaryIP: primary.0,
            secondaryIP: secondary?.0 ?? [0, 0, 0, 0],
            port: primary.1,
            fingerprint: invite.fingerprint,
            token: invite.token, ipv6: ipv6
        ) else { return nil }

        var marks: [ArcMark] = []
        var offset = 0
        for ring in 0..<10 {
            let radius = ringRadii[ring]
            let slots = ringSlots[ring]
            func marked(_ slot: Int) -> Bool {
                (words[offset + (slot >> 3)] & UInt8(128 >> (slot & 7))) != 0
            }
            var slot = 0
            while slot < slots {
                if !marked(slot) { slot += 1; continue }
                let start = slot
                while slot + 1 < slots && slot - start < 2 && marked(slot + 1) { slot += 1 }
                marks.append(ArcMark(
                    radius: radius,
                    startRad: Double(start) * 2.0 * .pi / Double(slots),
                    endRad: Double(slot) * 2.0 * .pi / Double(slots)
                ))
                slot += 1
            }
            offset += slots / 8
        }
        return marks
    }

    /// Parses `<ep1>[,<ep2>,...]#<43c-fp>.<43c-token>`.
    static func parseInvite(_ raw: String) -> Invite? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hashIdx = trimmed.firstIndex(of: "#") else { return nil }
        let epsPart = String(trimmed[..<hashIdx])
        let credsPart = String(trimmed[trimmed.index(after: hashIdx)...])
        let parts = credsPart.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let fp = String(parts[0])
        let tok = String(parts[1])
        guard decodeBase64URL(fp)?.count == 32, decodeBase64URL(tok)?.count == 32 else { return nil }
        let eps = epsPart.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard (1...24).contains(eps.count) else { return nil }
        var seen = Set<String>()
        var clean: [String] = []
        for ep in eps {
            guard PocketNet.parseEndpoint(ep) != nil else { return nil }
            if seen.insert(ep).inserted { clean.append(ep) }
        }
        return Invite(endpoints: clean, fingerprint: fp, token: tok)
    }

    static func packV2(
        primaryIP: [UInt8], secondaryIP: [UInt8] = [0, 0, 0, 0], port: UInt16,
        fingerprint: String, token: String, ipv6: [UInt8]? = nil
    ) -> [UInt8]? {
        guard primaryIP.count == 4, secondaryIP.count == 4, port > 0,
            let fp = decodeBase64URL(fingerprint), fp.count == 32,
            let tok = decodeBase64URL(token), tok.count == 32
        else { return nil }
        var payload = [UInt8]()
        payload.reserveCapacity(79)
        payload.append(ipv6 == nil ? 0xD2 : 0xD3)
        payload.append(contentsOf: primaryIP)
        payload.append(contentsOf: secondaryIP)
        payload.append(UInt8((port >> 8) & 0xFF))
        payload.append(UInt8(port & 0xFF))
        payload.append(contentsOf: fp)
        payload.append(contentsOf: tok)
        if let ipv6 {
            guard ipv6.count == 16 else { return nil }
            payload.append(contentsOf: ipv6)
        }
        let crc = PackageArchive.crc32Checksum(Data(payload))
        payload.append(UInt8((crc >> 24) & 0xFF))
        payload.append(UInt8((crc >> 16) & 0xFF))
        payload.append(UInt8((crc >> 8) & 0xFF))
        payload.append(UInt8(crc & 0xFF))
        return ReedSolomonGF256.encode(payload, eccCount: ipv6 == nil ? 26 : 10)
    }

    static func packV1(primaryIP: [UInt8], port: UInt16, fingerprint: String, token: String) -> [UInt8]? {
        guard primaryIP.count == 4, port > 0,
            let fp = decodeBase64URL(fingerprint), fp.count == 32,
            let tok = decodeBase64URL(token), tok.count == 32
        else { return nil }
        var payload = [UInt8]()
        payload.reserveCapacity(75)
        payload.append(0xD1)
        payload.append(contentsOf: primaryIP)
        payload.append(UInt8((port >> 8) & 0xFF))
        payload.append(UInt8(port & 0xFF))
        payload.append(contentsOf: fp)
        payload.append(contentsOf: tok)
        let crc = PackageArchive.crc32Checksum(Data(payload))
        payload.append(UInt8((crc >> 24) & 0xFF))
        payload.append(UInt8((crc >> 16) & 0xFF))
        payload.append(UInt8((crc >> 8) & 0xFF))
        payload.append(UInt8(crc & 0xFF))
        return ReedSolomonGF256.encode(payload, eccCount: 30)
    }

    static func unpack(_ codeword: [UInt8]) -> Invite? {
        guard codeword.count == totalBytes else { return nil }
        if let value = unpackEndpoints(codeword, v3: false) ?? unpackEndpoints(codeword, v3: true) { return value }
        return unpackV1(codeword)
    }

    private static func unpackEndpoints(_ codeword: [UInt8], v3: Bool) -> Invite? {
        guard let decoded = ReedSolomonGF256.decode(codeword, eccCount: v3 ? 10 : 26),
              decoded[0] == (v3 ? 0xD3 : 0xD2) else { return nil }
        let end = v3 ? 91 : 75
        let crc = decoded[end..<(end + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard PackageArchive.crc32Checksum(Data(decoded[0..<end])) == crc else { return nil }
        let port = (Int(decoded[9]) << 8) | Int(decoded[10])
        guard port > 0 else { return nil }
        let p1 = "\(decoded[1]).\(decoded[2]).\(decoded[3]).\(decoded[4])"
        var eps: [String] = []
        if decoded[1] != 0 || decoded[2] != 0 || decoded[3] != 0 || decoded[4] != 0 {
            eps.append("\(p1):\(port)")
        }
        if decoded[5] != 0 || decoded[6] != 0 || decoded[7] != 0 || decoded[8] != 0 {
            let p2 = "\(decoded[5]).\(decoded[6]).\(decoded[7]).\(decoded[8])"
            if p2 != p1 { eps.append("\(p2):\(port)") }
        }
        if v3 {
            let host = stride(from: 75, to: 91, by: 2).map { index in
                String((Int(decoded[index]) << 8) | Int(decoded[index + 1]), radix: 16)
            }.joined(separator: ":")
            guard PocketNet.classify(host) != nil else { return nil }
            eps.append("[\(host)]:\(port)")
        }
        if eps.isEmpty { eps.append("0.0.0.0:\(port)") }
        let fp = base64URLNoPad(Data(decoded[11..<43]))
        let tok = base64URLNoPad(Data(decoded[43..<75]))
        return Invite(endpoints: eps, fingerprint: fp, token: tok)
    }

    private static func unpackV1(_ codeword: [UInt8]) -> Invite? {
        guard let decoded = ReedSolomonGF256.decode(codeword, eccCount: 30), decoded[0] == 0xD1 else { return nil }
        let expectedCRC =
            (UInt32(decoded[71]) << 24) | (UInt32(decoded[72]) << 16) | (UInt32(decoded[73]) << 8)
            | UInt32(decoded[74])
        guard PackageArchive.crc32Checksum(Data(decoded[0..<71])) == expectedCRC else { return nil }
        let port = (Int(decoded[5]) << 8) | Int(decoded[6])
        guard port > 0 else { return nil }
        let p1 = "\(decoded[1]).\(decoded[2]).\(decoded[3]).\(decoded[4])"
        let fp = base64URLNoPad(Data(decoded[7..<39]))
        let tok = base64URLNoPad(Data(decoded[39..<71]))
        return Invite(endpoints: ["\(p1):\(port)"], fingerprint: fp, token: tok)
    }

    // MARK: - Optical Grayscale Decoder (Conic Fitting + Concentric-Ring Projective Homography)

    private struct Pt {
        let x: Double
        let y: Double
    }

    private struct GrayImage {
        let width: Int
        let height: Int
        let luma: [UInt8]

        @inline(__always)
        func sample(_ x: Double, _ y: Double) -> Double {
            if x < 0.0 || y < 0.0 || x > Double(width - 1) || y > Double(height - 1) { return -1.0 }
            let x0 = Int(floor(x))
            let y0 = Int(floor(y))
            let x1 = min(x0 + 1, width - 1)
            let y1 = min(y0 + 1, height - 1)
            let fx = x - Double(x0)
            let fy = y - Double(y0)
            let row0 = y0 * width
            let row1 = y1 * width
            let c00 = Double(luma[row0 + x0])
            let c10 = Double(luma[row0 + x1])
            let c01 = Double(luma[row1 + x0])
            let c11 = Double(luma[row1 + x1])
            let top = c00 + (c10 - c00) * fx
            let bottom = c01 + (c11 - c01) * fx
            return top + (bottom - top) * fy
        }

        func adaptiveDarkMask() -> [UInt8] {
            let stride = width + 1
            var integral = [Int](repeating: 0, count: stride * (height + 1))
            luma.withUnsafeBufferPointer { lumaBuf in
                integral.withUnsafeMutableBufferPointer { intBuf in
                    let src = lumaBuf.baseAddress!
                    let dst = intBuf.baseAddress!
                    for y in 0..<height {
                        var rowSum = 0
                        let srcRow = y * width
                        let dstRow = (y + 1) * stride
                        let prevRow = y * stride
                        for x in 0..<width {
                            rowSum += Int(src[srcRow + x])
                            dst[dstRow + x + 1] = dst[prevRow + x + 1] + rowSum
                        }
                    }
                }
            }

            let half = min(32, max(10, min(width, height) / 18))
            var dark = [UInt8](repeating: 0, count: width * height)
            luma.withUnsafeBufferPointer { lumaBuf in
                integral.withUnsafeBufferPointer { intBuf in
                    dark.withUnsafeMutableBufferPointer { darkBuf in
                        let src = lumaBuf.baseAddress!
                        let intPtr = intBuf.baseAddress!
                        let out = darkBuf.baseAddress!
                        for y in 0..<height {
                            let y0 = max(0, y - half)
                            let y1 = min(height, y + half + 1)
                            let row0 = y0 * stride
                            let row1 = y1 * stride
                            let dy = y1 - y0
                            let dstRow = y * width
                            for x in 0..<width {
                                let x0 = max(0, x - half)
                                let x1 = min(width, x + half + 1)
                                let area = (x1 - x0) * dy
                                let sum =
                                    intPtr[row1 + x1] - intPtr[row0 + x1]
                                    - intPtr[row1 + x0] + intPtr[row0 + x0]
                                let value = Int(src[dstRow + x])
                                let mean = sum / area
                                if value * 100 < mean * 88 && (mean - value) >= 14 {
                                    out[dstRow + x] = 1
                                }
                            }
                        }
                    }
                }
            }
            return dark
        }
    }

    private struct Conic {
        let mx: Double
        let my: Double
        let scale: Double
        let a: Double
        let b: Double
        let c: Double
        let d: Double
        let e: Double
        let centerU: Double
        let centerV: Double
        let centerX: Double
        let centerY: Double

        init(mx: Double, my: Double, scale: Double, a: Double, b: Double, c: Double, d: Double, e: Double) {
            self.mx = mx
            self.my = my
            self.scale = scale
            self.a = a
            self.b = b
            self.c = c
            self.d = d
            self.e = e
            let denom = 4.0 * a * c - b * b
            let cu = (-2.0 * c * d + b * e) / denom
            let cv = (-2.0 * a * e + b * d) / denom
            self.centerU = cu
            self.centerV = cv
            self.centerX = mx + scale * cu
            self.centerY = my + scale * cv
        }

        func radiusAlong(_ angle: Double) -> Double? {
            let ca = cos(angle)
            let sa = sin(angle)
            let q2 = a * ca * ca + b * ca * sa + c * sa * sa
            if q2 <= 1e-9 { return nil }
            let f0 = a * centerU * centerU + b * centerU * centerV + c * centerV * centerV + d * centerU + e * centerV - 1.0
            if f0 >= -1e-9 { return nil }
            return sqrt(-f0 / q2) * scale
        }

        func sampsonDistance(_ x: Double, _ y: Double) -> Double {
            let u = (x - mx) / scale
            let v = (y - my) / scale
            let value = a * u * u + b * u * v + c * v * v + d * u + e * v - 1.0
            let gx = 2.0 * a * u + b * v + d
            let gy = b * u + 2.0 * c * v + e
            let grad = hypot(gx, gy)
            return grad > 1e-9 ? abs(value) / grad * scale : Double.infinity
        }

        func scaled(_ factor: Double) -> Conic {
            let f0 = a * centerU * centerU + b * centerU * centerV + c * centerV * centerV + d * centerU + e * centerV - 1.0
            let k = -f0
            let inv = 1.0 / (k * factor * factor)
            return Conic(mx: centerX, my: centerY, scale: scale, a: a * inv, b: b * inv, c: c * inv, d: 0.0, e: 0.0)
        }

        static func circle(cx: Double, cy: Double, radius: Double) -> Conic {
            Conic(mx: cx, my: cy, scale: radius, a: 1.0, b: 0.0, c: 1.0, d: 0.0, e: 0.0)
        }
    }

    private struct ProjectiveMap {
        let mx: Double
        let my: Double
        let scale: Double
        let u0: Double
        let v0: Double
        let px: Double
        let py: Double
        let ca: Double
        let sa: Double
        let s1: Double
        let s2: Double

        @inline(__always)
        func toCanonical(_ x: Double, _ y: Double) -> Pt? {
            let du = (x - mx) / scale - u0
            let dv = (y - my) / scale - v0
            let w = 1.0 + px * du + py * dv
            if w <= 1e-4 { return nil }
            let rx = du / w
            let ry = dv / w
            return Pt(x: s1 * (ca * rx + sa * ry), y: s2 * (-sa * rx + ca * ry))
        }

        @inline(__always)
        func toImage(_ cx: Double, _ cy: Double) -> Pt? {
            let p1 = cx / s1
            let p2 = cy / s2
            let rx = ca * p1 - sa * p2
            let ry = sa * p1 + ca * p2
            let w = 1.0 - px * rx - py * ry
            if w <= 1e-4 { return nil }
            let du = rx / w
            let dv = ry / w
            return Pt(x: mx + scale * (u0 + du), y: my + scale * (v0 + dv))
        }
    }

    private struct Component {
        let minX: Int
        let maxX: Int
        let minY: Int
        let maxY: Int
        let count: Int
        let touchedBorder: Bool
        let points: [Pt]

        var width: Int { maxX - minX + 1 }
        var height: Int { maxY - minY + 1 }
    }

    private struct Candidate {
        let conic: Conic
        let priority: Int
    }

    /// Decodes a Desket Bound Code from a strided 8-bit luma plane (e.g. CVPixelBuffer Y-plane).
    /// Tries a crisp centered square around the viewfinder first, with optional full-frame fallback.
    static func decodeLumaPlane(
        baseAddress: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        includeFullFrameFallback: Bool = true
    ) -> Invite? {
        guard width >= 64, height >= 64, bytesPerRow >= width else { return nil }

        // 1. Center square ROI (covers circular viewfinder with generous margin, eliminates monitor clutter)
        let cropSize = min(width, height)
        let cropX = (width - cropSize) / 2
        let cropY = (height - cropSize) / 2
        let centerImage = extractBoxAveraged(
            base: baseAddress, bytesPerRow: bytesPerRow,
            originX: cropX, originY: cropY,
            srcWidth: cropSize, srcHeight: cropSize,
            maxSide: 760
        )
        if let found = readGray(centerImage) {
            return found
        }

        // 2. Optional full-frame fallback (downscaled cleanly) if the code is off-center
        if includeFullFrameFallback && (width != height) {
            let fullImage = extractBoxAveraged(
                base: baseAddress, bytesPerRow: bytesPerRow,
                originX: 0, originY: 0,
                srcWidth: width, srcHeight: height,
                maxSide: 640
            )
            if let found = readGray(fullImage) {
                return found
            }
        }
        return nil
    }

    private static func extractBoxAveraged(
        base: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        originX: Int,
        originY: Int,
        srcWidth: Int,
        srcHeight: Int,
        maxSide: Int
    ) -> GrayImage {
        let step = max(1, (max(srcWidth, srcHeight) + maxSide - 1) / maxSide)
        let outW = srcWidth / step
        let outH = srcHeight / step
        var luma = [UInt8](repeating: 0, count: outW * outH)

        luma.withUnsafeMutableBufferPointer { dstBuf in
            let dst = dstBuf.baseAddress!
            if step == 1 {
                for y in 0..<outH {
                    let srcRow = base.advanced(by: (originY + y) * bytesPerRow + originX)
                    dst.advanced(by: y * outW).update(from: srcRow, count: outW)
                }
            } else if step == 2 {
                for y in 0..<outH {
                    let r0 = base.advanced(by: (originY + y * 2) * bytesPerRow + originX)
                    let r1 = r0.advanced(by: bytesPerRow)
                    let dRow = dst.advanced(by: y * outW)
                    for x in 0..<outW {
                        let sx = x << 1
                        let sum = Int(r0[sx]) + Int(r0[sx + 1]) + Int(r1[sx]) + Int(r1[sx + 1])
                        dRow[x] = UInt8((sum + 2) >> 2)
                    }
                }
            } else {
                let area = step * step
                let halfArea = area >> 1
                for y in 0..<outH {
                    let sy0 = originY + y * step
                    let dRow = dst.advanced(by: y * outW)
                    for x in 0..<outW {
                        let sx0 = originX + x * step
                        var sum = 0
                        for dy in 0..<step {
                            let row = base.advanced(by: (sy0 + dy) * bytesPerRow + sx0)
                            for dx in 0..<step {
                                sum += Int(row[dx])
                            }
                        }
                        dRow[x] = UInt8((sum + halfArea) / area)
                    }
                }
            }
        }
        return GrayImage(width: outW, height: outH, luma: luma)
    }

    /// Decodes a Desket Bound Code from a contiguous 8-bit grayscale buffer (`width * height` bytes).
    static func decodeGrayscale(_ luma: [UInt8], width: Int, height: Int) -> Invite? {
        guard width >= 64, height >= 64, luma.count >= width * height else { return nil }
        if max(width, height) <= 800 {
            let pixels = luma.count == width * height ? luma : Array(luma[0..<(width * height)])
            return readGray(GrayImage(width: width, height: height, luma: pixels))
        }
        return luma.withUnsafeBufferPointer { buf in
            decodeLumaPlane(baseAddress: buf.baseAddress!, width: width, height: height, bytesPerRow: width)
        }
    }

    private static func readGray(_ gray: GrayImage) -> Invite? {
        let dark = gray.adaptiveDarkMask()
        for candidate in discoverCandidates(gray: gray, dark: dark) {
            guard let outer = sampleOuterRing(gray: gray, coarse: candidate.conic) else { continue }
            guard let map = refineProjectiveMap(gray: gray, dark: dark, outer: outer) else { continue }
            for northRad in findOrientations(gray: gray, map: map) {
                if let invite = decodeAtOrientation(gray: gray, map: map, northRad: northRad) {
                    return invite
                }
            }
        }
        return nil
    }

    private static func solveLinear(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        let n = rhs.count
        var a = matrix
        var b = rhs
        for col in 0..<n {
            var pivot = col
            var best = abs(a[col][col])
            for row in (col + 1)..<n {
                let value = abs(a[row][col])
                if value > best {
                    best = value
                    pivot = row
                }
            }
            if best < 1e-12 { return nil }
            if pivot != col {
                a.swapAt(col, pivot)
                b.swapAt(col, pivot)
            }
            let diag = a[col][col]
            for row in (col + 1)..<n {
                let factor = a[row][col] / diag
                if factor == 0.0 { continue }
                for k in (col + 1)..<n { a[row][k] -= factor * a[col][k] }
                b[row] -= factor * b[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<n { sum -= a[row][k] * x[k] }
            let val = sum / a[row][row]
            if !val.isFinite { return nil }
            x[row] = val
        }
        return x
    }

    private static func fitConicRaw(_ points: [Pt]) -> Conic? {
        guard points.count >= 8 else { return nil }
        var mx = 0.0
        var my = 0.0
        for p in points {
            mx += p.x
            my += p.y
        }
        let invN = 1.0 / Double(points.count)
        mx *= invN
        my *= invN
        var scale = 0.0
        for p in points { scale += hypot(p.x - mx, p.y - my) }
        scale *= invN
        guard scale >= 6.0 else { return nil }

        var ata = [[Double]](repeating: [Double](repeating: 0, count: 5), count: 5)
        var atb = [Double](repeating: 0, count: 5)
        var row = [Double](repeating: 0, count: 5)
        for p in points {
            let u = (p.x - mx) / scale
            let v = (p.y - my) / scale
            row[0] = u * u
            row[1] = u * v
            row[2] = v * v
            row[3] = u
            row[4] = v
            for i in 0..<5 {
                atb[i] += row[i]
                for j in i..<5 { ata[i][j] += row[i] * row[j] }
            }
        }
        for i in 0..<5 {
            for j in 0..<i { ata[i][j] = ata[j][i] }
        }
        guard let params = solveLinear(ata, atb) else { return nil }
        let a = params[0]
        let b = params[1]
        let c = params[2]
        let d = params[3]
        let e = params[4]
        guard a > 0.0, c > 0.0, 4.0 * a * c - b * b > 1e-6 else { return nil }
        let conic = Conic(mx: mx, my: my, scale: scale, a: a, b: b, c: c, d: d, e: e)
        let f0 =
            a * conic.centerU * conic.centerU + b * conic.centerU * conic.centerV
            + c * conic.centerV * conic.centerV + d * conic.centerU + e * conic.centerV - 1.0
        guard f0 < -1e-6 else { return nil }
        return conic
    }

    private static func fitConicRobust(_ points: [Pt], minInliers: Int, maxMedianError: Double) -> Conic? {
        guard let initial = fitConicRaw(points) else { return nil }
        let distances = points.map { initial.sampsonDistance($0.x, $0.y) }
        let sorted = distances.sorted()
        let median = sorted[sorted.count / 2]
        let threshold = max(2.4, median * 2.6)
        var inliers: [Pt] = []
        inliers.reserveCapacity(points.count)
        for i in 0..<points.count where distances[i] <= threshold {
            inliers.append(points[i])
        }
        guard inliers.count >= minInliers else { return nil }
        guard let refined = fitConicRaw(inliers) else { return nil }
        let finalErrors = inliers.map { refined.sampsonDistance($0.x, $0.y) }.sorted()
        guard finalErrors[finalErrors.count / 2] <= maxMedianError else { return nil }
        return refined
    }

    private static func fitCircle(_ points: [Pt]) -> (cx: Double, cy: Double, r: Double)? {
        guard points.count >= 6 else { return nil }
        var ata = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
        var atb = [Double](repeating: 0, count: 3)
        var row = [Double](repeating: 0, count: 3)
        for p in points {
            row[0] = 2.0 * p.x
            row[1] = 2.0 * p.y
            row[2] = 1.0
            let rhs = p.x * p.x + p.y * p.y
            for i in 0..<3 {
                atb[i] += row[i] * rhs
                for j in i..<3 { ata[i][j] += row[i] * row[j] }
            }
        }
        for i in 0..<3 {
            for j in 0..<i { ata[i][j] = ata[j][i] }
        }
        guard let sol = solveLinear(ata, atb) else { return nil }
        let r2 = sol[2] + sol[0] * sol[0] + sol[1] * sol[1]
        guard r2 > 16.0 else { return nil }
        return (sol[0], sol[1], sqrt(r2))
    }

    private static func buildProjectiveMap(conic: Conic, center: Pt) -> ProjectiveMap? {
        let u0 = (center.x - conic.mx) / conic.scale
        let v0 = (center.y - conic.my) / conic.scale
        let dPrime = conic.d + 2.0 * conic.a * u0 + conic.b * v0
        let ePrime = conic.e + conic.b * u0 + 2.0 * conic.c * v0
        let fPrime =
            conic.a * u0 * u0 + conic.b * u0 * v0 + conic.c * v0 * v0 + conic.d * u0 + conic.e * v0 - 1.0
        guard fPrime < -1e-6 else { return nil }
        let k = -fPrime
        let bigA = conic.a / k
        let bigB = conic.b / k
        let bigC = conic.c / k
        let px = -dPrime / (2.0 * k)
        let py = -ePrime / (2.0 * k)
        let m11 = bigA + px * px
        let m12 = bigB * 0.5 + px * py
        let m22 = bigC + py * py
        guard m11 > 1e-9, m11 * m22 - m12 * m12 > 1e-9 else { return nil }
        let angle = 0.5 * atan2(2.0 * m12, m11 - m22)
        let ca = cos(angle)
        let sa = sin(angle)
        let l1 = m11 * ca * ca + 2.0 * m12 * ca * sa + m22 * sa * sa
        let l2 = m11 * sa * sa - 2.0 * m12 * ca * sa + m22 * ca * ca
        guard l1 > 1e-9, l2 > 1e-9 else { return nil }
        return ProjectiveMap(
            mx: conic.mx, my: conic.my, scale: conic.scale, u0: u0, v0: v0,
            px: px, py: py, ca: ca, sa: sa,
            s1: outerRadius * sqrt(l1), s2: outerRadius * sqrt(l2)
        )
    }

    private static func bfsComponent(
        dark: [UInt8],
        visited: inout [UInt8],
        width: Int,
        height: Int,
        startX: Int,
        startY: Int,
        queue: inout [Int],
        maxPixels: Int
    ) -> Component? {
        let startIdx = startY * width + startX
        visited[startIdx] = 1
        var head = 0
        var tail = 0
        queue[tail] = startIdx
        tail += 1
        var minX = startX
        var maxX = startX
        var minY = startY
        var maxY = startY
        var touchedBorder = startX == 0 || startX == width - 1 || startY == 0 || startY == height - 1
        var sampled: [Pt] = []
        sampled.reserveCapacity(256)
        var sampleStride = 1

        let overflowed: Bool = dark.withUnsafeBufferPointer { darkBuf in
            visited.withUnsafeMutableBufferPointer { visBuf in
                queue.withUnsafeMutableBufferPointer { qBuf in
                    let dPtr = darkBuf.baseAddress!
                    let vPtr = visBuf.baseAddress!
                    let qPtr = qBuf.baseAddress!
                    while head < tail {
                        let idx = qPtr[head]
                        head += 1
                        let x = idx % width
                        let y = idx / width
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                        if x == 0 || x == width - 1 || y == 0 || y == height - 1 { touchedBorder = true }
                        if head % sampleStride == 0 {
                            sampled.append(Pt(x: Double(x), y: Double(y)))
                            if sampled.count >= 256 {
                                var write = 0
                                var i = 0
                                while i < sampled.count {
                                    sampled[write] = sampled[i]
                                    write += 1
                                    i += 2
                                }
                                sampled.removeLast(sampled.count - write)
                                sampleStride *= 2
                            }
                        }
                        for k in 0..<8 {
                            let nx = x + dx8[k]
                            let ny = y + dy8[k]
                            if nx < 0 || nx >= width || ny < 0 || ny >= height { continue }
                            let nIdx = ny * width + nx
                            if dPtr[nIdx] == 0 || vPtr[nIdx] != 0 { continue }
                            vPtr[nIdx] = 1
                            if tail >= maxPixels { return true }
                            qPtr[tail] = nIdx
                            tail += 1
                        }
                    }
                    return false
                }
            }
        }
        if overflowed || sampled.count < 8 { return nil }
        return Component(
            minX: minX, maxX: maxX, minY: minY, maxY: maxY,
            count: tail, touchedBorder: touchedBorder, points: sampled
        )
    }

    private static func discoverCandidates(gray: GrayImage, dark: [UInt8]) -> [Candidate] {
        let w = gray.width
        let h = gray.height
        let minDim = Double(min(w, h))
        var visited = [UInt8](repeating: 0, count: w * h)
        let maxPixels = max(4096, (w * h) / 6)
        var queue = [Int](repeating: 0, count: maxPixels)
        var candidates: [Candidate] = []

        func consider(_ comp: Component) {
            if comp.touchedBorder { return }
            let bw = Double(comp.width)
            let bh = Double(comp.height)
            let fill = Double(comp.count) / (bw * bh)
            let aspect = bw / bh
            if max(bw, bh) >= minDim * 0.20 && bw <= Double(w) * 0.96 && bh <= Double(h) * 0.96 && fill < 0.30 {
                if min(bw, bh) >= minDim * 0.20 && aspect >= 0.40 && aspect <= 2.5,
                    let full = fitConicRobust(
                        comp.points, minInliers: max(12, comp.points.count / 3),
                        maxMedianError: max(6.0, min(bw, bh) * 0.05)
                    )
                {
                    candidates.append(Candidate(conic: full, priority: 2000 + comp.count))
                    return
                }
                if let arc = fitCircle(comp.points) {
                    let (cx, cy, r) = arc
                    if r >= minDim * 0.12 && r <= minDim * 0.52
                        && cx >= r * 0.4 && cx <= Double(w) - r * 0.4
                        && cy >= r * 0.4 && cy <= Double(h) - r * 0.4
                    {
                        let errs = comp.points.map { abs(hypot($0.x - cx, $0.y - cy) - r) }.sorted()
                        if errs[errs.count / 2] < max(5.0, r * 0.08) {
                            candidates.append(
                                Candidate(conic: Conic.circle(cx: cx, cy: cy, radius: r), priority: 1000 + comp.count))
                        }
                    }
                }
            } else if bw >= minDim * 0.05 && bw <= minDim * 0.28
                && bh >= minDim * 0.05 && bh <= minDim * 0.28
                && aspect >= 0.42 && aspect <= 2.4 && fill < 0.60
            {
                let inner: Conic? =
                    fitConicRobust(
                        comp.points, minInliers: max(8, comp.points.count / 3),
                        maxMedianError: max(3.5, min(bw, bh) * 0.10)
                    )
                    ?? fitCircle(comp.points).map { Conic.circle(cx: $0.cx, cy: $0.cy, radius: $0.r) }
                guard let inner,
                    let rx = inner.radiusAlong(0.0),
                    let ry = inner.radiusAlong(.pi / 2.0)
                else { return }
                var whiteMoat = 0
                for step in 0..<8 {
                    let angle = Double(step) * .pi / 4.0
                    guard let baseR = inner.radiusAlong(angle) else { continue }
                    let rad = baseR * 1.25
                    let px = Int((inner.centerX + rad * cos(angle)).rounded())
                    let py = Int((inner.centerY + rad * sin(angle)).rounded())
                    if px >= 0 && px < w && py >= 0 && py < h && dark[py * w + px] == 0 {
                        whiteMoat += 1
                    }
                }
                if whiteMoat >= 5
                    && rx * (outerRadius / innerRadius) <= Double(w) * 0.65
                    && ry * (outerRadius / innerRadius) <= Double(h) * 0.65
                {
                    candidates.append(
                        Candidate(conic: inner.scaled(outerRadius / innerRadius), priority: 500 + comp.count))
                }
            }
        }

        let scanLines = 24
        for i in 1...scanLines {
            let y = h * i / (scanLines + 1)
            let row = y * w
            for x in 1..<(w - 1) {
                if dark[row + x] != 0 && visited[row + x] == 0 {
                    if let comp = bfsComponent(
                        dark: dark, visited: &visited, width: w, height: h,
                        startX: x, startY: y, queue: &queue, maxPixels: maxPixels
                    ) {
                        consider(comp)
                    }
                }
            }
        }
        for i in 1...scanLines {
            let x = w * i / (scanLines + 1)
            for y in 1..<(h - 1) {
                let idx = y * w + x
                if dark[idx] != 0 && visited[idx] == 0 {
                    if let comp = bfsComponent(
                        dark: dark, visited: &visited, width: w, height: h,
                        startX: x, startY: y, queue: &queue, maxPixels: maxPixels
                    ) {
                        consider(comp)
                    }
                }
            }
        }

        var deduped: [Candidate] = []
        for candidate in candidates.sorted(by: { $0.priority > $1.priority }) {
            guard let r0 = candidate.conic.radiusAlong(0.0) else { continue }
            let isDup = deduped.contains { existing in
                guard let r1 = existing.conic.radiusAlong(0.0) else { return false }
                let dist = hypot(existing.conic.centerX - candidate.conic.centerX, existing.conic.centerY - candidate.conic.centerY)
                return dist < min(r0, r1) * 0.22 && abs(r0 - r1) < max(r0, r1) * 0.22
            }
            if !isDup { deduped.append(candidate) }
            if deduped.count >= 8 { break }
        }
        return deduped
    }

    private static func sampleOuterRing(gray: GrayImage, coarse: Conic) -> Conic? {
        var points: [Pt] = []
        points.reserveCapacity(72)
        for i in 0..<72 {
            let angle = Double(i) * 2.0 * .pi / 72.0
            guard let radial = coarse.radiusAlong(angle) else { continue }
            let ca = cos(angle)
            let sa = sin(angle)
            let tMin = 0.89
            let tMax = 1.11
            let steps = max(16, Int(((tMax - tMin) * radial * 1.4).rounded()))
            var samples = [Double](repeating: 0, count: steps + 1)
            var valid = true
            var minVal = 255.0
            var maxVal = 0.0
            for k in 0...steps {
                let t = tMin + (tMax - tMin) * Double(k) / Double(steps)
                let v = gray.sample(coarse.centerX + t * radial * ca, coarse.centerY + t * radial * sa)
                if v < 0.0 {
                    valid = false
                    break
                }
                samples[k] = v
                if v < minVal { minVal = v }
                if v > maxVal { maxVal = v }
            }
            if !valid || maxVal - minVal < 22.0 { continue }
            let threshold = minVal + (maxVal - minVal) * 0.48
            var bestT = -1.0
            var bestDiff = Double.infinity
            var k = 0
            while k <= steps {
                if samples[k] >= threshold {
                    k += 1
                    continue
                }
                let start = k
                while k <= steps && samples[k] < threshold { k += 1 }
                let end = k - 1
                if start == 0 || end == steps { continue }
                let widthT = Double(end - start + 1) / Double(steps) * (tMax - tMin)
                if widthT < 0.008 || widthT > 0.095 { continue }
                var num = 0.0
                var den = 0.0
                for j in start...end {
                    let weight = threshold - samples[j]
                    num += Double(j) * weight
                    den += weight
                }
                let centerK = den > 1e-6 ? num / den : Double(start + end) * 0.5
                let midT = tMin + (tMax - tMin) * centerK / Double(steps)
                let diff = abs(midT - 1.0)
                if diff < bestDiff {
                    bestDiff = diff
                    bestT = midT
                }
            }
            if bestT > 0.0 {
                points.append(Pt(x: coarse.centerX + bestT * radial * ca, y: coarse.centerY + bestT * radial * sa))
            }
        }
        guard points.count >= 34 else { return nil }
        return fitConicRobust(points, minInliers: 30, maxMedianError: 2.2)
    }

    private static func findInnerRingInitialCenter(dark: [UInt8], width: Int, height: Int, outer: Conic) -> Pt {
        guard let rx = outer.radiusAlong(0.0), let ry = outer.radiusAlong(.pi / 2.0) else {
            return Pt(x: outer.centerX, y: outer.centerY)
        }
        let minSize = min(rx, ry) * 2.0 * 0.11
        let maxSize = max(rx, ry) * 2.0 * 0.40
        let left = max(1, Int(outer.centerX - rx * 0.42))
        let right = min(width - 2, Int(outer.centerX + rx * 0.42))
        let top = max(1, Int(outer.centerY - ry * 0.42))
        let bottom = min(height - 2, Int(outer.centerY + ry * 0.42))
        if right <= left + 4 || bottom <= top + 4 { return Pt(x: outer.centerX, y: outer.centerY) }

        var visited = [UInt8](repeating: 0, count: width * height)
        let maxPixels = min(32768, max(512, Int(rx * ry * 0.5)))
        var queue = [Int](repeating: 0, count: maxPixels)
        var bestCenter: Pt?
        var bestScore = Double.infinity

        for i in 1...10 {
            let y = top + (bottom - top) * i / 11
            let row = y * width
            for x in left...right {
                if dark[row + x] == 0 || visited[row + x] != 0 { continue }
                guard let comp = bfsComponent(
                    dark: dark, visited: &visited, width: width, height: height,
                    startX: x, startY: y, queue: &queue, maxPixels: maxPixels
                ) else { continue }
                if comp.touchedBorder { continue }
                let bw = Double(comp.width)
                let bh = Double(comp.height)
                if bw < minSize || bw > maxSize || bh < minSize || bh > maxSize { continue }
                let aspect = bw / bh
                if aspect < 0.42 || aspect > 2.4 || Double(comp.count) / (bw * bh) > 0.65 { continue }
                let inner: Conic? =
                    fitConicRobust(comp.points, minInliers: max(8, comp.points.count / 3), maxMedianError: 3.0)
                    ?? fitCircle(comp.points).map { Conic.circle(cx: $0.cx, cy: $0.cy, radius: $0.r) }
                guard let inner else { continue }
                let dist = hypot(inner.centerX - outer.centerX, inner.centerY - outer.centerY)
                if dist > max(rx, ry) * 0.35 { continue }
                let expectedR = (rx + ry) * 0.5 * (innerRadius / outerRadius)
                guard let irx = inner.radiusAlong(0.0), let iry = inner.radiusAlong(.pi / 2.0) else { continue }
                let actualR = (irx + iry) * 0.5
                let score = abs(actualR - expectedR) / expectedR
                if score < 0.38 && score < bestScore {
                    bestScore = score
                    bestCenter = Pt(x: inner.centerX, y: inner.centerY)
                }
            }
        }
        return bestCenter ?? Pt(x: outer.centerX, y: outer.centerY)
    }

    private static func refineProjectiveMap(gray: GrayImage, dark: [UInt8], outer: Conic) -> ProjectiveMap? {
        var center = findInnerRingInitialCenter(dark: dark, width: gray.width, height: gray.height, outer: outer)
        guard let initialMap = buildProjectiveMap(conic: outer, center: center) else { return nil }

        var innerPoints: [Pt] = []
        innerPoints.reserveCapacity(36)
        let steps = 32
        let rStart = 45.0
        let rEnd = 25.0
        var profile = [Double](repeating: 0, count: steps + 1)
        for i in 0..<36 {
            let angle = Double(i) * 2.0 * .pi / 36.0
            let ca = cos(angle)
            let sa = sin(angle)
            var valid = true
            var minVal = 255.0
            var maxVal = 0.0
            for k in 0...steps {
                let r = rStart + (rEnd - rStart) * Double(k) / Double(steps)
                guard let pt = initialMap.toImage(r * ca, r * sa) else {
                    valid = false
                    break
                }
                let v = gray.sample(pt.x, pt.y)
                if v < 0.0 {
                    valid = false
                    break
                }
                profile[k] = v
                if v < minVal { minVal = v }
                if v > maxVal { maxVal = v }
            }
            if !valid || maxVal - minVal < 22.0 { continue }
            let threshold = minVal + (maxVal - minVal) * 0.50
            var k = 0
            while k <= steps && profile[k] < threshold { k += 1 }
            while k <= steps && profile[k] >= threshold { k += 1 }
            if k > steps { continue }
            let darkStart = k
            while k <= steps && profile[k] < threshold { k += 1 }
            let darkEnd = k - 1
            if darkEnd >= steps { continue }
            let widthR = Double(darkEnd - darkStart + 1) / Double(steps) * (rStart - rEnd)
            if widthR < 1.5 || widthR > 12.0 { continue }
            var num = 0.0
            var den = 0.0
            for j in darkStart...darkEnd {
                let wgt = threshold - profile[j]
                num += Double(j) * wgt
                den += wgt
            }
            let midK = den > 1e-6 ? num / den : Double(darkStart + darkEnd) * 0.5
            let midR = rStart + (rEnd - rStart) * midK / Double(steps)
            if let pt = initialMap.toImage(midR * ca, midR * sa) {
                innerPoints.append(pt)
            }
        }
        guard innerPoints.count >= 16 else { return nil }

        for _ in 0..<4 {
            guard let map = buildProjectiveMap(conic: outer, center: center) else { return nil }
            let canonical = innerPoints.compactMap { map.toCanonical($0.x, $0.y) }
            guard canonical.count >= 14, let coarse = fitCircle(canonical) else { return nil }
            let filtered = canonical.filter { abs(hypot($0.x - coarse.cx, $0.y - coarse.cy) - innerRadius) < 6.5 }
            guard filtered.count >= 12 else { return nil }
            let refined = fitCircle(filtered) ?? coarse
            guard let nextCenter = map.toImage(refined.cx, refined.cy) else { return nil }
            center = nextCenter
            if hypot(refined.cx, refined.cy) < 0.02 { break }
        }

        guard let finalMap = buildProjectiveMap(conic: outer, center: center) else { return nil }
        let radii = innerPoints.compactMap { finalMap.toCanonical($0.x, $0.y) }.map { hypot($0.x, $0.y) }.sorted()
        guard radii.count >= 14 else { return nil }
        let medianRadius = radii[radii.count / 2]
        guard medianRadius >= 29.0 && medianRadius <= 43.0 else { return nil }
        let radialErrors = radii.map { abs($0 - medianRadius) }.sorted()
        guard radialErrors[radialErrors.count / 2] <= 2.8 else { return nil }
        return finalMap
    }

    private static func findOrientations(gray: GrayImage, map: ProjectiveMap) -> [Double] {
        var raw = [Double](repeating: 0, count: 360)
        for deg in 0..<360 {
            let rad = Double(deg) * .pi / 180.0
            guard let pt = map.toImage(outerRadius * cos(rad), outerRadius * sin(rad)) else { return [] }
            let v = gray.sample(pt.x, pt.y)
            if v < 0.0 { return [] }
            raw[deg] = v
        }
        let sorted = raw.sorted()
        let darkLevel = sorted[36]
        let lightLevel = sorted[352]
        let span = lightLevel - darkLevel
        guard span >= 18.0 else { return [] }
        var darkness = [Double](repeating: 0, count: 360)
        for i in 0..<360 {
            let d = (lightLevel - raw[i]) / span
            darkness[i] = min(1.0, max(0.0, d))
        }

        var scores = [Double](repeating: 0, count: 360)
        for deg in 0..<360 {
            var score = 0.0
            for delta in -1...1 {
                score += (darkness[(deg + delta + 360) % 360] - 0.35) * 2.0
            }
            for delta in 4...7 {
                score += (0.55 - darkness[(deg + delta) % 360]) * 4.0
                score += (0.55 - darkness[(deg - delta + 360) % 360]) * 4.0
            }
            for delta in 10...18 {
                score += (darkness[(deg + delta) % 360] - 0.45) * 1.5
                score += (darkness[(deg - delta + 360) % 360] - 0.45) * 1.5
            }
            scores[deg] = score
        }

        let order = (0..<360).sorted { scores[$0] > scores[$1] }
        var peaks: [Int] = []
        for deg in order {
            if scores[deg] < 5.0 { break }
            let tooClose = peaks.contains { existing in
                let diff = abs(existing - deg)
                return min(diff, 360 - diff) < 15
            }
            if !tooClose { peaks.append(deg) }
            if peaks.count >= 3 { break }
        }

        return peaks.map { peak in
            var leftEdge = -8.0
            for offset in 3...14 {
                if darkness[(peak - offset + 360) % 360] > 0.5 {
                    leftEdge = -Double(offset)
                    break
                }
            }
            var rightEdge = 8.0
            for offset in 3...14 {
                if darkness[(peak + offset) % 360] > 0.5 {
                    rightEdge = Double(offset)
                    break
                }
            }
            return (Double(peak) + (leftEdge + rightEdge) * 0.5) * .pi / 180.0
        }
    }

    private static func decodeAtOrientation(gray: GrayImage, map: ProjectiveMap, northRad: Double) -> Invite? {
        let baseAngle = northRad + .pi / 2.0
        let angleOffsets = [0.0, 0.45, -0.45, 0.9, -0.9]
        let scaleFactors = [1.0, 1.012, 0.988]
        let biases = [0.50, 0.44, 0.56]
        let sx = sampleCoords.x
        let sy = sampleCoords.y
        var values = [Double](repeating: 0, count: totalBits)
        var ringDark = [Double](repeating: 0, count: 10)
        var ringLight = [Double](repeating: 0, count: 10)
        var bytes = [UInt8](repeating: 0, count: totalBytes)

        for radialScale in scaleFactors {
            for deltaDeg in angleOffsets {
                let angle = baseAngle + deltaDeg * .pi / 180.0
                let c = cos(angle) * radialScale
                let s = sin(angle) * radialScale
                var valid = true
                for bit in 0..<totalBits {
                    let x = sx[bit] * c - sy[bit] * s
                    let y = sx[bit] * s + sy[bit] * c
                    guard let pt = map.toImage(x, y) else {
                        valid = false
                        break
                    }
                    let v = gray.sample(pt.x, pt.y)
                    if v < 0.0 {
                        valid = false
                        break
                    }
                    values[bit] = v
                }
                if !valid { continue }

                var offset = 0
                for ring in 0..<10 {
                    let slots = ringSlots[ring]
                    var slice = Array(values[offset..<(offset + slots)])
                    slice.sort()
                    ringDark[ring] = slice[slots * 15 / 100]
                    ringLight[ring] = slice[slots * 85 / 100]
                    offset += slots
                }

                for bias in biases {
                    for i in 0..<totalBytes { bytes[i] = 0 }
                    var bit = 0
                    for ring in 0..<10 {
                        let threshold = ringDark[ring] + (ringLight[ring] - ringDark[ring]) * bias
                        let slots = ringSlots[ring]
                        for _ in 0..<slots {
                            if values[bit] < threshold {
                                bytes[bit >> 3] |= UInt8(0x80 >> (bit & 7))
                            }
                            bit += 1
                        }
                    }
                    if let invite = unpack(bytes) {
                        return invite
                    }
                }
            }
        }
        return nil
    }
}
