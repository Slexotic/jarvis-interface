import Foundation
import AVFoundation
import SwiftUI

/// Audio waveform peaks for the timeline song row (beat matching by eye).
enum Waveform {
    static func peaks(url: URL, buckets: Int = 400) -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVNumberOfChannelsKey: 1
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var samples: [Float] = []
        samples.reserveCapacity(1_000_000)
        while reader.status == .reading {
            guard let buffer = output.copyNextSampleBuffer(),
                  let block = CMSampleBufferGetDataBuffer(buffer) else { break }
            let length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            let status = data.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0,
                                                  dataLength: length,
                                                  destination: base)
            }
            guard status == noErr else { break }
            let count = length / MemoryLayout<Int16>.size
            data.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: Int16.self)
                for i in 0..<count {
                    samples.append(abs(Float(ptr[i])) / 32768)
                }
            }
            if samples.count > 8_000_000 { break }
        }
        guard !samples.isEmpty else { return [] }
        let per = max(1, samples.count / buckets)
        var result: [Float] = []
        result.reserveCapacity(buckets)
        for b in 0..<buckets {
            let start = b * per
            if start >= samples.count { break }
            let end = min(samples.count, start + per)
            result.append(samples[start..<end].max() ?? 0)
        }
        return result
    }
}

struct WaveformView: View {
    let peaks: [Float]
    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty else { return }
            let barW = size.width / CGFloat(peaks.count)
            for (i, peak) in peaks.enumerated() {
                let h = max(1, CGFloat(peak) * size.height)
                let rect = CGRect(x: CGFloat(i) * barW,
                                  y: (size.height - h) / 2,
                                  width: max(1, barW * 0.7), height: h)
                context.fill(Path(rect), with: .color(.white.opacity(0.55)))
            }
        }
    }
}
