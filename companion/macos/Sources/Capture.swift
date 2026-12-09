import AVFoundation
import CoreMedia
import ScreenCaptureKit

final class Feed {
    private let lock = NSLock()
    private var levels = Spectrum.silence
    private var updated: TimeInterval = -.infinity
    private let demo: Bool
    private let started = ProcessInfo.processInfo.systemUptime

    init(demo: Bool = false) { self.demo = demo }

    func publish(_ levels: [Int]) {
        lock.lock()
        self.levels = levels
        updated = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    func frame() -> Frame {
        let now = ProcessInfo.processInfo.systemUptime
        if demo {
            let t = now - started
            let levels = (0..<Spectrum.bandCount).map { index in
                let wave = sin(t * 4 - Double(index) * 0.56)
                return Int((wave + 1) * 8)
            }
            return Frame(levels: levels, title: "PixelViz test", state: "playing")
        }
        lock.lock()
        defer { lock.unlock() }
        guard now - updated < 0.25, levels.contains(where: { $0 > 0 }) else { return .silent }
        return Frame(levels: levels, title: "", state: "playing")
    }
}

enum CaptureError: LocalizedError {
    case noDisplay
    var errorDescription: String? { "No display is available for system-audio capture. Try again after logging into macOS." }
}

final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let feed: Feed
    private let spectrum = Spectrum()
    private let audioQueue = DispatchQueue(label: "pixelviz.audio", qos: .userInitiated)
    private let onFailure: (Error) -> Void
    private var stream: SCStream?

    init(feed: Feed, onFailure: @escaping (Error) -> Void) {
        self.feed = feed
        self.onFailure = onFailure
    }

    @MainActor func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        // No .screen or .microphone output is attached.
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    @MainActor func stop() async {
        if let stream {
            self.stream = nil
            try? await stream.stopCapture()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onFailure(error) }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, buffer.isValid, CMSampleBufferDataIsReady(buffer),
              let description = buffer.formatDescription,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mChannelsPerFrame == 1 else { return }
        try? buffer.withAudioBufferList { list, _ in
            guard let audio = list.first, let data = audio.mData else { return }
            let count = min(buffer.numSamples, Int(audio.mDataByteSize) / MemoryLayout<Float>.stride)
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)
            if let levels = spectrum.append(samples, sampleRate: format.mSampleRate) { feed.publish(levels) }
        }
    }
}
