import Foundation
import AVFoundation
import Photos
import Combine

/// Renders the project with the same composition/compositor as preview.
final class Exporter: ObservableObject {
    @Published var isExporting = false
    @Published var progress: Double = 0
    @Published var exportedURL: URL? = nil
    @Published var message: String = ""

    private var session: AVAssetExportSession?
    private var timer: Timer?
    private var lastProgress: Float = 0
    private var lastProgressAt = Date()

    /// Project changed: any previous render no longer matches it.
    func invalidate() {
        guard !isExporting else { return }
        exportedURL = nil
        message = ""
        progress = 0
    }

    func export(project: JEProject, preset: String = AVAssetExportPresetHighestQuality,
                mediaURL: @escaping (String) -> URL) {
        guard !isExporting else { return }
        guard project.layers.contains(where: { $0.enabled && $0.kind != .null }) else {
            message = "Add a clip or layer before rendering"
            return
        }
        let built = CompositionBuilder.build(project: project, mediaURL: mediaURL)
        guard let session = AVAssetExportSession(asset: built.composition,
                                                 presetName: preset) else {
            message = "Export not available for this project"
            return
        }
        let safeName = ExportNaming.safeFileName(project.name)
        let out = ProjectStore.exportsDir
            .appendingPathComponent("\(safeName)-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: out)
        session.outputURL = out
        session.outputFileType = .mp4
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.shouldOptimizeForNetworkUse = true
        // Work area: export only the marked range when set.
        let rangeStart = min(max(project.workStart ?? 0, 0), built.duration)
        let rangeEnd = min(max(project.workEnd ?? built.duration, rangeStart + 0.05),
                           built.duration)
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: rangeStart, preferredTimescale: 600),
            duration: CMTime(seconds: rangeEnd - rangeStart, preferredTimescale: 600))
        self.session = session
        isExporting = true
        progress = 0
        exportedURL = nil
        message = "Rendering…"

        lastProgress = 0
        lastProgressAt = Date()
        if !built.warnings.isEmpty {
            message = "Rendering… (\(built.warnings.joined(separator: "; ")))"
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let s = self.session else { return }
            self.progress = Double(s.progress)
            if s.progress > self.lastProgress + 0.001 {
                self.lastProgress = s.progress
                self.lastProgressAt = Date()
            } else if Date().timeIntervalSince(self.lastProgressAt) > 120 {
                // No progress for 2 minutes: fail instead of hanging forever.
                s.cancelExport()
                self.message = "Export stalled and was cancelled"
            }
        }
        session.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.timer?.invalidate()
                self.isExporting = false
                switch session.status {
                case .completed:
                    self.progress = 1
                    self.exportedURL = out
                    self.message = "Export complete — no watermark"
                    Self.pruneOldExports(keeping: out)
                case .cancelled:
                    try? FileManager.default.removeItem(at: out)
                    if !self.message.contains("stalled") {
                        self.message = "Export cancelled"
                    }
                default:
                    try? FileManager.default.removeItem(at: out)
                    self.message = "Export failed: \(session.error?.localizedDescription ?? "unknown error")"
                }
            }
        }
    }

    func cancel() {
        session?.cancelExport()
    }

    func saveToPhotos() {
        guard let url = exportedURL else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self?.message = "Photos permission denied" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                DispatchQueue.main.async {
                    self?.message = success ? "Saved to Photos"
                        : "Save failed: \(error?.localizedDescription ?? "unknown")"
                }
            }
        }
    }
}


extension Exporter {
    /// Keep only the newest few renders; exports are big and storage is not.
    static func pruneOldExports(keeping keep: URL, maxKeep: Int = 5) {
        let dir = ProjectStore.exportsDir
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(maxKeep) where file != keep {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
