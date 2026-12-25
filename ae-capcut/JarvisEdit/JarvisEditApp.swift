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
    // CapCut-style palette: black background, white text, teal/cyan accents (original styling)
    static let background = Color(red: 0.04, green: 0.04, blue: 0.05)      // near-black
    static let panel = Color(red: 0.09, green: 0.09, blue: 0.10)          // dark sheet
    static let panelLight = Color(red: 0.16, green: 0.16, blue: 0.17)     // raised dark
    static let border = Color.white.opacity(0.14)
    static let accent = Color(red: 0.10, green: 0.85, blue: 0.80)         // teal/cyan
    static let accent2 = Color(red: 0.20, green: 0.75, blue: 1.0)        // cyan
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
