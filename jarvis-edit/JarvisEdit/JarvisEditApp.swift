import SwiftUI
import AVFoundation

@main
struct JarvisEditApp: App {
    @StateObject private var store = ProjectStore()

    init() {
        // Preview audio must play even with the silent switch on.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}

/// Dark pro-editor palette.
enum JETheme {
    // Charcoal-gray pro workspace palette (original styling, tutorial-familiar layout)
    static let background = Color(red: 0.145, green: 0.145, blue: 0.15)   // #252526
    static let panel = Color(red: 0.19, green: 0.19, blue: 0.20)          // #303033
    static let panelLight = Color(red: 0.24, green: 0.24, blue: 0.25)     // #3D3D40
    static let border = Color.white.opacity(0.14)
    static let accent = Color(red: 0.30, green: 0.60, blue: 1.0)          // selection blue
    static let accent2 = Color(red: 0.55, green: 0.45, blue: 1.0)
    static let textDim = Color(white: 0.66)
    static let beat = Color(red: 1.0, green: 0.45, blue: 0.35)
}

/// Panel header tab, like the workspace panels in desktop compositors:
/// a raised tab with the panel name on a darker strip.
struct PanelHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9))
                    .foregroundColor(JETheme.textDim)
                Text(title)
                    .font(.caption.bold())
                    .foregroundColor(.white)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(JETheme.textDim)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(JETheme.panelLight)
            .overlay(alignment: .bottom) {
                Rectangle().fill(JETheme.accent).frame(height: 2)
            }
            Spacer()
        }
        .background(Color.black.opacity(0.25))
        .overlay(alignment: .bottom) {
            Rectangle().fill(JETheme.border).frame(height: 1)
        }
    }
}
