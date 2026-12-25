import Foundation
import AVFoundation
import CoreMedia
import SwiftUI

/// Thread-safe cancellation flag: a detached scan task never sees
/// the outer task's cancellation, so the caller flips this instead.
final class WaveformCancelFlag {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Audio waveform peaks for the timeline song row (beat matching by eye).
enum Waveform {
    static func peaks(url: URL, buckets: Int = 400,
                      cancelFlag: WaveformCancelFlag? = nil) -> [Float] {
        guard buckets > 0 else { return [] }
        let buckets = min(buckets, 50000)
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVNumberOfChannelsKey: 1,
            // Hi-res files decoded at full rate (768kHz = ~276MB
            // copied) just to fill peak buckets.
            AVSampleRateKey: 44100
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        // Validate duration BEFORE reading: invalid metadata must not
        // start a scan we then abandon without cancelling.
        let rawDuration = track.timeRange.duration.seconds
        guard rawDuration.isFinite, rawDuration > 0 else { return [] }
        guard reader.startReading() else { return [] }

        // Stream into time buckets using the track duration: peaks stay
        // aligned for songs of any length and memory stays O(buckets),
        // not O(samples).
        // Clamp >24h to the import cap instead of refusing the scan.
        let duration = min(rawDuration, 86400)
        var result = [Float](repeating: 0, count: buckets)
        var sampleIndex = 0
        var sampleRate = 44100.0
        var rateLocked = false
        // Edit-list/start-offset audio: sample PTS carries the
        // offset; bucket by PTS relative to track start so peaks
        // align with what the compositor inserts.
        let trackStart = track.timeRange.start.seconds.isFinite
            ? track.timeRange.start.seconds : 0
        var emptyBuffers = 0
        // Partial peaks must never read as success: beat detection
        // would replace good beats with a truncated set. Only a
        // natural EOF (or the understated-duration stop) succeeds.
        var completedNaturally = false
        while reader.status == .reading {
            if Task.isCancelled || cancelFlag?.isCancelled == true {
                reader.cancelReading(); return []
            }
            guard let buffer = output.copyNextSampleBuffer() else {
                // Nil buffer at EOF is normal completion; nil with
                // any other status is a reader failure.
                // Nil error is not proof of EOF: a reader can die
                // mid-file without populating error, and partial
                // peaks must never replace good beats.
                completedNaturally = reader.status == .completed
                reader.cancelReading(); break
            }
            // A buffer with no data block is skippable (like the
            // zero-length case below), not EOF: one such buffer
            // mid-song must not discard every peak.
            guard let block = CMSampleBufferGetDataBuffer(buffer) else {
                emptyBuffers += 1
                if emptyBuffers > 100 { reader.cancelReading(); return [] }
                continue
            }
            // Freeze the first valid rate: a mid-stream change would
            // make bucket mapping discontinuous.
            if !rateLocked,
               let format = CMSampleBufferGetFormatDescription(buffer),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                let rate = asbd.pointee.mSampleRate
                if rate.isFinite, rate > 0 { sampleRate = min(max(rate, 8000), 1536000); rateLocked = true }
            }
            // Even byte count only: bindMemory(to: Int16.self) traps
            // if the buffer length is not a multiple of 2.
            let length = CMBlockBufferGetDataLength(block) & ~1
            // Zero-length buffers spin forever if the reader keeps
            // returning them; a giant buffer is an unbounded alloc.
            guard length > 0 else {
                emptyBuffers += 1
                if emptyBuffers > 100 { reader.cancelReading(); return [] }
                continue
            }
            emptyBuffers = 0
            guard length <= 64 * 1024 * 1024 else {
                reader.cancelReading(); return []
            }
            var data = Data(count: length)
            let status = data.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0,
                                                  dataLength: length,
                                                  destination: base)
            }
            guard status == noErr else { reader.cancelReading(); return [] }
            let count = length / MemoryLayout<Int16>.size
            let totalSamples = max(1.0, duration * sampleRate)
            // Stride-sample very long audio: buckets need peaks, not
            // every sample of a multi-hour file (thermal/CPU).
            // Denominator 20000/bucket: at 2000 a 3-minute song
            // sampled every 9th sample and understated peaks.
            let strideStep = max(1, Int(min(1_000_000, totalSamples
                                         / Double(buckets * 20000))))
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            let bufferStartSample = pts.isFinite
                ? (pts - trackStart) * sampleRate
                : Double(sampleIndex)
            var cancelledInside = false
            data.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Int16.self)
                for i in stride(from: 0, to: count, by: strideStep) {
                    // Huge single buffer: cancel must interrupt
                    // the peak loop, not just the next buffer.
                    if i % (strideStep * 200_000) == 0, i > 0,
                       Task.isCancelled
                        || cancelFlag?.isCancelled == true {
                        cancelledInside = true
                        break
                    }
                    let ratio = (bufferStartSample + Double(i)) / totalSamples
                        * Double(buckets)
                    let bucket = Int(min(max(ratio.isFinite ? ratio : 0, 0),
                                         Double(buckets - 1)))
                    let v = abs(Float(ptr[i])) / 32768
                    if v > result[bucket] { result[bucket] = v }
                }
            }
            if cancelledInside { reader.cancelReading(); return [] }
            sampleIndex += count
            // Crafted file understating duration: stop near expected
            // end. PTS-based, not sample count: a rate above the old
            // 384k clamp hit the count stop at ~52% of the song and
            // returned half-empty peaks as "success".
            let pastEnd = pts.isFinite
                ? (pts - trackStart) > (rawDuration > 86400
                    ? 86400 : duration * 1.05 + 1)
                : Double(sampleIndex) > (rawDuration > 86400
                    ? 86400 * sampleRate
                    : duration * sampleRate * 1.05 + 44100)
            if pastEnd {
                // Understated metadata: peaks cover the stated
                // duration, which is what callers map over.
                completedNaturally = true
                reader.cancelReading(); break
            }
        }
        if reader.status == .completed { completedNaturally = true }
        // Zero decoded samples = unreadable, not silent song.
        return completedNaturally && sampleIndex > 0 ? result : []
    }
}

struct WaveformView: View {
    let peaks: [Float]
    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty, size.width > 0, size.height > 0 else { return }
            // Downsample to pixel columns: peaks can hold 20k buckets,
            // drawing every bar per redraw wastes CPU for sub-pixel
            // bars. Aggregate max per column so peaks never vanish.
            let columns = max(1, min(peaks.count, Int(size.width), 2048))
            let barW = size.width / CGFloat(columns)
            for i in 0..<columns {
                let lo = i * peaks.count / columns
                let hi = max(lo + 1, (i + 1) * peaks.count / columns)
                var peak: Float = 0
                for j in lo..<min(hi, peaks.count) where peaks[j].isFinite {
                    if peaks[j] > peak { peak = peaks[j] }
                }
                let level = min(max(peak, 0), 1)
                let h = max(1, CGFloat(level) * size.height)
                let rect = CGRect(x: CGFloat(i) * barW,
                                  y: (size.height - h) / 2,
                                  width: max(1, barW * 0.7), height: h)
                context.fill(Path(rect), with: .color(.white.opacity(0.55)))
            }
        }
    }
}
