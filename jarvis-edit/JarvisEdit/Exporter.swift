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
        let safeName = String(project.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-").prefix(60))
        let out = ProjectStore.exportsDir
            .appendingPathComponent("\(safeName)-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: out)
        session.outputURL = out
        session.outputFileType = .mp4
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.shouldOptimizeForNetworkUse = true
        session.timeRange = CMTimeRange(start: .zero,
                                        duration: CMTime(seconds: built.duration, preferredTimescale: 600))
        self.session = session
        isExporting = true
        progress = 0
        exportedURL = nil
        message = "Rendering…"

        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let s = self.session else { return }
            self.progress = Double(s.progress)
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
                case .cancelled:
                    self.message = "Export cancelled"
                default:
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
