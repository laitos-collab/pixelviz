import Foundation

/// Converts 48 kHz PCM to PixelViz's 18 log-spaced bands (40 Hz–16 kHz).
final class Spectrum {
    static let bandCount = 18
    static let windowSize = 4096
    static let silence = [Int](repeating: 0, count: bandCount)

    private let n = Spectrum.windowSize
    private let window = (0..<windowSize).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(windowSize - 1)) }
    private var ring = [Double](repeating: 0, count: windowSize)
    private var re = [Double](repeating: 0, count: windowSize)
    private var im = [Double](repeating: 0, count: windowSize)
    private var pos = 0
    private var count = 0
    private var sinceAnalysis = 0
    private var reference = -40.0
    private var rate = 48_000.0

    // Called from one audio queue. No PCM is written to disk or sent over the network.
    func append(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> [Int]? {
        guard sampleRate.isFinite, sampleRate >= 8_000 else { return nil }
        if rate != sampleRate {
            rate = sampleRate
            count = 0
            sinceAnalysis = 0
            reference = -40
        }
        for sample in samples {
            ring[pos] = sample.isFinite ? Double(sample) : 0
            pos = (pos + 1) % n
        }
        count = min(n, count + samples.count)
        sinceAnalysis += samples.count
        let hop = Int(rate / 30)
        guard count == n, sinceAnalysis >= hop else { return nil }
        // Keep samples beyond this hop, so buffer sizes that aren't divisors
        // of the hop don't pull the analysis rate below 30 Hz.
        sinceAnalysis %= hop
        return analyse()
    }

    private func analyse() -> [Int] {
        var peak = 0.0
        for i in 0..<n {
            let sample = ring[(pos + i) % n]
            peak = max(peak, abs(sample))
            re[i] = sample * window[i]
            im[i] = 0
        }
        reference = max(-55, reference - 0.15)
        guard peak > 0.0002 else { return Self.silence }

        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while (j & bit) != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j) }
        }
        var length = 2
        while length <= n {
            let angle = -2 * Double.pi / Double(length)
            let wr = cos(angle), wi = sin(angle)
            for offset in stride(from: 0, to: n, by: length) {
                var cr = 1.0, ci = 0.0
                for i in offset..<(offset + length / 2) {
                    let k = i + length / 2
                    let real = re[k] * cr - im[k] * ci
                    let imag = re[k] * ci + im[k] * cr
                    re[k] = re[i] - real
                    im[k] = im[i] - imag
                    re[i] += real
                    im[i] += imag
                    (cr, ci) = (cr * wr - ci * wi, ci * wr + cr * wi)
                }
            }
            length *= 2
        }

        let db = (0..<Self.bandCount).map { band -> Double in
            let low = 40 * pow(400, Double(band) / Double(Self.bandCount))
            let high = 40 * pow(400, Double(band + 1) / Double(Self.bandCount))
            let start = max(1, Int(ceil(low * Double(n) / rate)))
            let end = min(n / 2, max(start + 1, Int(ceil(high * Double(n) / rate))))
            guard start < end else { return -120 }
            let power = (start..<end).reduce(0.0) { $0 + re[$1] * re[$1] + im[$1] * im[$1] }
            return 10 * log10(power * 16 / (Double(end - start) * Double(n * n)) + 1e-12)
                + 3 * log2(sqrt(low * high) / 1000)
        }
        reference = max(reference, db.max() ?? -55)
        return db.map { min(16, max(0, Int((($0 - reference + 42) * 16 / 42).rounded()))) }
    }
}
