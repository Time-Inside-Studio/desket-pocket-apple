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

/// Desket Bound Code v1/v2 binary encoder/decoder and optical 8-bit grayscale decoder.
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
        fingerprint: String, token: String
    ) -> [UInt8]? {
        guard primaryIP.count == 4, secondaryIP.count == 4, port > 0,
            let fp = decodeBase64URL(fingerprint), fp.count == 32,
            let tok = decodeBase64URL(token), tok.count == 32
        else { return nil }
        var payload = [UInt8]()
        payload.reserveCapacity(79)
        payload.append(0xD2)
        payload.append(contentsOf: primaryIP)
        payload.append(contentsOf: secondaryIP)
        payload.append(UInt8((port >> 8) & 0xFF))
        payload.append(UInt8(port & 0xFF))
        payload.append(contentsOf: fp)
        payload.append(contentsOf: tok)
        let crc = PackageArchive.crc32Checksum(Data(payload))
        payload.append(UInt8((crc >> 24) & 0xFF))
        payload.append(UInt8((crc >> 16) & 0xFF))
        payload.append(UInt8((crc >> 8) & 0xFF))
        payload.append(UInt8(crc & 0xFF))
        return ReedSolomonGF256.encode(payload, eccCount: 26)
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
        if let v2 = unpackV2(codeword) { return v2 }
        return unpackV1(codeword)
    }

    private static func unpackV2(_ codeword: [UInt8]) -> Invite? {
        guard let decoded = ReedSolomonGF256.decode(codeword, eccCount: 26), decoded[0] == 0xD2 else { return nil }
        let expectedCRC =
            (UInt32(decoded[75]) << 24) | (UInt32(decoded[76]) << 16) | (UInt32(decoded[77]) << 8)
            | UInt32(decoded[78])
        guard PackageArchive.crc32Checksum(Data(decoded[0..<75])) == expectedCRC else { return nil }
        let port = (Int(decoded[9]) << 8) | Int(decoded[10])
        guard port > 0 else { return nil }
        let p1 = "\(decoded[1]).\(decoded[2]).\(decoded[3]).\(decoded[4])"
        var eps = ["\(p1):\(port)"]
        if decoded[5] != 0 || decoded[6] != 0 || decoded[7] != 0 || decoded[8] != 0 {
            let p2 = "\(decoded[5]).\(decoded[6]).\(decoded[7]).\(decoded[8])"
            if p2 != p1 { eps.append("\(p2):\(port)") }
        }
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

    // MARK: - Optical Grayscale Decoder (Ring Geometry + Projective Sampling)

    /// Decodes a Desket Bound Code from an 8-bit grayscale image buffer (`width * height` bytes).
    static func decodeGrayscale(_ luma: [UInt8], width: Int, height: Int) -> Invite? {
        guard width >= 120, height >= 120, luma.count >= width * height else { return nil }

        // Downscale if larger than 640px on shortest side for speed
        let scaleDown = max(1, min(width, height) / 480)
        let w = width / scaleDown
        let h = height / scaleDown
        var gray = [UInt8](repeating: 0, count: w * h)
        if scaleDown == 1 {
            gray = Array(luma[0..<(w * h)])
        } else {
            for y in 0..<h {
                let sy = y * scaleDown * width
                let dy = y * w
                for x in 0..<w {
                    gray[dy + x] = luma[sy + x * scaleDown]
                }
            }
        }

        // Build integral image for adaptive local mean (window ~ 1/10 of min dim)
        let rowStride = w + 1
        var integral = [Int](repeating: 0, count: (h + 1) * rowStride)
        for y in 0..<h {
            var rowSum = 0
            let srcOff = y * w
            let dstOff = (y + 1) * rowStride
            let prevOff = y * rowStride
            for x in 0..<w {
                rowSum += Int(gray[srcOff + x])
                integral[dstOff + x + 1] = integral[prevOff + x + 1] + rowSum
            }
        }

        let rad = max(12, min(w, h) / 14)
        var dark = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - rad)
            let y1 = min(h, y + rad + 1)
            for x in 0..<w {
                let x0 = max(0, x - rad)
                let x1 = min(w, x + rad + 1)
                let area = (y1 - y0) * (x1 - x0)
                let sum =
                    integral[y1 * rowStride + x1] - integral[y0 * rowStride + x1] - integral[y1 * rowStride + x0]
                    + integral[y0 * rowStride + x0]
                let mean = sum / max(1, area)
                let val = Int(gray[y * w + x])
                if Double(val) < Double(mean) * 0.88 && (mean - val) >= 14 {
                    dark[y * w + x] = 1
                }
            }
        }

        // Find large dark connected components that look like the outer ring
        var visited = [UInt8](repeating: 0, count: w * h)
        var candidates: [(cx: Double, cy: Double, rx: Double, ry: Double, score: Int)] = []
        var queue = [Int]()
        let stepY = max(1, h / 28)
        let stepX = max(1, w / 28)
        let minDim = Double(min(w, h))

        for sy in stride(from: stepY, to: h - stepY, by: stepY) {
            for sx in stride(from: stepX, to: w - stepX, by: stepX) {
                let start = sy * w + sx
                if dark[start] == 0 || visited[start] != 0 { continue }
                visited[start] = 1
                queue.removeAll(keepingCapacity: true)
                queue.append(start)
                var head = 0
                var minX = sx
                var maxX = sx
                var minY = sy
                var maxY = sy
                var sumX = 0.0
                var sumY = 0.0
                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    let cx = cur % w
                    let cy = cur / w
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }
                    sumX += Double(cx)
                    sumY += Double(cy)
                    if queue.count > 120_000 { break }
                    let yMin = max(0, cy - 1)
                    let yMax = min(h - 1, cy + 1)
                    let xMin = max(0, cx - 1)
                    let xMax = min(w - 1, cx + 1)
                    for ny in yMin...yMax {
                        let row = ny * w
                        for nx in xMin...xMax {
                            let idx = row + nx
                            if dark[idx] != 0 && visited[idx] == 0 {
                                visited[idx] = 1
                                queue.append(idx)
                            }
                        }
                    }
                }
                let bw = Double(maxX - minX + 1)
                let bh = Double(maxY - minY + 1)
                guard bw >= minDim * 0.24, bh >= minDim * 0.24, bw <= Double(w) * 0.99, bh <= Double(h) * 0.99 else {
                    continue
                }
                let aspect = max(bw, bh) / max(1, min(bw, bh))
                guard aspect <= 2.2 else { continue }
                let fillRatio = Double(queue.count) / max(1, bw * bh)
                guard fillRatio >= 0.015, fillRatio <= 0.35 else { continue }
                let cx = Double(minX + maxX) * 0.5
                let cy = Double(minY + maxY) * 0.5
                candidates.append((cx, cy, bw * 0.5, bh * 0.5, queue.count))
            }
        }

        // Also include centered fallback candidate (helpful for tightly framed synthetic images)
        let sorted =
            candidates.sorted { ($0.rx + $0.ry) > ($1.rx + $1.ry) }.prefix(6)
            + [(Double(w) * 0.5, Double(h) * 0.5, minDim * 0.403, minDim * 0.403, 0)]

        for cand in sorted {
            if let found = tryDecodeCandidate(gray: gray, w: w, h: h, cx: cand.cx, cy: cand.cy, rx: cand.rx, ry: cand.ry) {
                return found
            }
        }
        return nil
    }

    private static func sampleLuma(_ gray: [UInt8], w: Int, h: Int, x: Double, y: Double) -> Double {
        let fx = min(Double(w - 2), max(0, x))
        let fy = min(Double(h - 2), max(0, y))
        let ix = Int(fx)
        let iy = Int(fy)
        let tx = fx - Double(ix)
        let ty = fy - Double(iy)
        let v00 = Double(gray[iy * w + ix])
        let v10 = Double(gray[iy * w + ix + 1])
        let v01 = Double(gray[(iy + 1) * w + ix])
        let v11 = Double(gray[(iy + 1) * w + ix + 1])
        return (v00 * (1 - tx) + v10 * tx) * (1 - ty) + (v01 * (1 - tx) + v11 * tx) * ty
    }

    private static func tryDecodeCandidate(
        gray: [UInt8], w: Int, h: Int, cx: Double, cy: Double, rx: Double, ry: Double
    ) -> Invite? {
        // Refine outer ring center & radii via 72-ray radial dark-minimum search
        var bestCx = cx
        var bestCy = cy
        var bestRx = rx
        var bestRy = ry

        for _ in 0..<2 {
            var ptsX: [Double] = []
            var ptsY: [Double] = []
            for k in 0..<72 {
                let angle = Double(k) * 2.0 * .pi / 72.0
                let ca = cos(angle)
                let sa = sin(angle)
                let baseR = hypot(bestRx * ca, bestRy * sa)
                var minVal = 255.0
                var maxVal = 0.0
                var minR = baseR
                let rLo = baseR * 0.88
                let rHi = baseR * 1.12
                let steps = 16
                for s in 0...steps {
                    let r = rLo + (rHi - rLo) * Double(s) / Double(steps)
                    let px = bestCx + r * ca
                    let py = bestCy + r * sa
                    guard px >= 1, px < Double(w - 2), py >= 1, py < Double(h - 2) else { continue }
                    let v = sampleLuma(gray, w: w, h: h, x: px, y: py)
                    if v < minVal {
                        minVal = v
                        minR = r
                    }
                    if v > maxVal { maxVal = v }
                }
                if maxVal - minVal >= 22 {
                    ptsX.append(bestCx + minR * ca)
                    ptsY.append(bestCy + minR * sa)
                }
            }
            if ptsX.count >= 40 {
                let minX = ptsX.min()!
                let maxX = ptsX.max()!
                let minY = ptsY.min()!
                let maxY = ptsY.max()!
                bestCx = (minX + maxX) * 0.5
                bestCy = (minY + maxY) * 0.5
                bestRx = (maxX - minX) * 0.5
                bestRy = (maxY - minY) * 0.5
            }
        }

        // Find north orientation by scanning 360 degrees along outer ring (r = 158)
        // North has bright white gap (~16 deg) with dark polaris dot right at center (0, -158)
        // So outer ring profile around north has a distinctive bright-dark-bright notch!
        var profile = [Double](repeating: 0, count: 360)
        for deg in 0..<360 {
            let rad = Double(deg) * .pi / 180.0
            let px = bestCx + bestRx * cos(rad)
            let py = bestCy + bestRy * sin(rad)
            profile[deg] = sampleLuma(gray, w: w, h: h, x: px, y: py)
        }

        var scores = [(deg: Int, score: Double)]()
        scores.reserveCapacity(360)
        for deg in 0..<360 {
            // North dot at `deg` is dark; +/- 4..7 deg is white gap; +/- 12..18 deg is dark outer arc
            let centerVal = profile[deg]
            let gapL = (profile[(deg + 355) % 360] + profile[(deg + 354) % 360] + profile[(deg + 356) % 360]) / 3.0
            let gapR = (profile[(deg + 5) % 360] + profile[(deg + 4) % 360] + profile[(deg + 6) % 360]) / 3.0
            let arcL = (profile[(deg + 344) % 360] + profile[(deg + 346) % 360]) / 2.0
            let arcR = (profile[(deg + 14) % 360] + profile[(deg + 16) % 360]) / 2.0
            let score = (gapL + gapR) - centerVal - 0.5 * (arcL + arcR)
            scores.append((deg, score))
        }
        scores.sort { $0.score > $1.score }

        var topPeaks: [Int] = []
        for entry in scores {
            let tooClose = topPeaks.contains { existing in
                let diff = abs(existing - entry.deg)
                return min(diff, 360 - diff) < 12
            }
            if !tooClose {
                topPeaks.append(entry.deg)
                if topPeaks.count >= 4 { break }
            }
        }

        // Sample 10 rings across small scale/angle/bias perturbations
        let scales = [1.0, 1.012, 0.988, 1.022, 0.978]
        let angleOffsets = [0.0, 0.45, -0.45, 0.9, -0.9]
        let biases = [0.50, 0.44, 0.56]

        for northDeg in topPeaks {
            // In canonical coords, north is -90 deg (-pi/2), so rotation = (northDeg + 90) deg
            let baseRot = Double(northDeg + 90) * .pi / 180.0
            for sc in scales {
                let sRx = (bestRx / outerRadius) * sc
                let sRy = (bestRy / outerRadius) * sc
                for aOff in angleOffsets {
                    let rot = baseRot + aOff * .pi / 180.0
                    var ringSamples: [[Double]] = []
                    ringSamples.reserveCapacity(10)
                    for rIdx in 0..<10 {
                        let r = ringRadii[rIdx]
                        let slots = ringSlots[rIdx]
                        var vals = [Double](repeating: 0, count: slots)
                        for s in 0..<slots {
                            let theta = Double(s) * 2.0 * .pi / Double(slots) + rot
                            let px = bestCx + r * sRx * cos(theta)
                            let py = bestCy + r * sRy * sin(theta)
                            vals[s] = sampleLuma(gray, w: w, h: h, x: px, y: py)
                        }
                        ringSamples.append(vals)
                    }

                    for bias in biases {
                        var bytes = [UInt8](repeating: 0, count: totalBytes)
                        var bitIndex = 0
                        for rIdx in 0..<10 {
                            let vals = ringSamples[rIdx]
                            let sortedVals = vals.sorted()
                            let p15 = sortedVals[max(0, Int(Double(sortedVals.count) * 0.15))]
                            let p85 = sortedVals[min(sortedVals.count - 1, Int(Double(sortedVals.count) * 0.85))]
                            let thresh = p15 + (p85 - p15) * bias
                            for v in vals {
                                if v < thresh {
                                    bytes[bitIndex >> 3] |= UInt8(0x80 >> (bitIndex & 7))
                                }
                                bitIndex += 1
                            }
                        }
                        if let invite = unpack(bytes) {
                            return invite
                        }
                    }
                }
            }
        }
        return nil
    }
}
