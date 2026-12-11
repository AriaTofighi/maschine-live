import AVFoundation

public struct Waveform: Equatable {
    public let peaks: [Float]
    public let seconds: Double

    public init(peaks: [Float], seconds: Double) {
        self.peaks = peaks
        self.seconds = seconds
    }

    public static func read(_ url: URL, cancelled: () -> Bool = { false }) throws -> Waveform? {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let length = file.length
        guard length > 0, file.processingFormat.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else { return nil }
        var peaks = [Float](repeating: 0, count: 96)
        var position: Int64 = 0
        while position < length {
            if cancelled() { return nil }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, length - position)))
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { return nil }
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                for frame in 0..<Int(buffer.frameLength) {
                    let bucket = Int((position + Int64(frame)) * Int64(peaks.count) / length)
                    peaks[bucket] = max(peaks[bucket], abs(samples[frame]))
                }
            }
            position += Int64(buffer.frameLength)
        }
        return Waveform(peaks: peaks, seconds: Double(length) / file.processingFormat.sampleRate)
    }
}

/// All file I/O and cache access runs on one worker. Superseded selections stop between chunks.
public final class WaveformCache {
    private struct Key: Hashable {
        let url: URL
        let size: Int?
        let modified: Date?
    }
    private let queue = OperationQueue()
    private var cache = [Key: Waveform]()
    private var order = [Key]()

    public init() { queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .utility }

    public func load(_ path: String?, completion: @escaping (Waveform?) -> Void) {
        queue.cancelAllOperations()
        guard let path else { return }
        let job = BlockOperation()
        job.addExecutionBlock { [weak job, weak self] in
            guard let job, let self, !job.isCancelled else { return }
            let url = URL(fileURLWithPath: path)
            let metadata = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let key = Key(url: url, size: metadata?.fileSize, modified: metadata?.contentModificationDate)
            let result = self.cache[key] ?? (try? Waveform.read(url) { job.isCancelled })
            if let result, !job.isCancelled, self.cache[key] == nil {
                if self.order.count >= 32 { self.cache.removeValue(forKey: self.order.removeFirst()) }
                self.order.append(key)
                self.cache[key] = result
            }
            DispatchQueue.main.async { if !job.isCancelled { completion(result) } }
        }
        queue.addOperation(job)
    }
}
