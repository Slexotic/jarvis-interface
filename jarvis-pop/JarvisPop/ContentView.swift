import SwiftUI
import AVKit

struct ContentView: View {
    @StateObject private var engine = JarvisEngine()
    @State private var showSettings = false
    @State private var apiKey = ""
    @AppStorage("model") private var model = "qwen/qwen3.7-flash:free"

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 24) {
                Spacer()
                JarvisCore(active: engine.state != .off,
                           excited: engine.state == .awake || engine.state == .speaking)
                    .frame(width: 220, height: 220)
                Text(engine.state.rawValue)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.cyan)
                if !engine.heard.isEmpty {
                    Text(engine.heard).foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center).padding(.horizontal)
                }
                if !engine.reply.isEmpty {
                    Text(engine.reply).foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center).padding(.horizontal)
                }
                Text(engine.statusLine)
                    .font(.footnote).foregroundStyle(.white.opacity(0.45))
                    .multilineTextAlignment(.center).padding(.horizontal)
                Spacer()
                HStack(spacing: 14) {
                    Button(engine.state == .off ? "Start listening" : "Stop") {
                        if engine.state == .off { engine.start() } else { engine.stop() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Float in corner") { PiPController.shared.start(engine: engine) }
                        .buttonStyle(.bordered)
                        .disabled(!AVPictureInPictureController.isPictureInPictureSupported())
                    Button("Settings") { showSettings = true }
                        .buttonStyle(.bordered)
                }
                .padding(.bottom, 28)
            }
        }
        .onAppear {
            // Orb floats into the corner as soon as listening starts, so it is
            // already there on the Home Screen / in other apps at wake time.
            engine.onReady = { PiPController.shared.start(engine: engine) }
        }
        .sheet(isPresented: $showSettings) {
            Form {
                Section("Brain (free xKiro model)") {
                    SecureField("xKiro API key", text: $apiKey)
                    TextField("Model", text: $model)
                    Button("Save key") { if !apiKey.isEmpty { Keychain.save(apiKey, for: "xkiro-key") } }
                }
                Section {
                    Text("The key stays in this iPhone's Keychain. Free models only unless you approve spend.")
                        .font(.footnote)
                }
            }
        }
    }
}

/// Jarvis orb, from Mister Exotic's reference photo (2026-12-22): a glossy
/// glass sphere with smoky curling wisps and a glowing center core, recolored
/// blue/cyan. Asset: jarvis-orb.png (cropped from the approved mockup).
/// It floats: gentle bob, blue glow, spring pop + brighter core on wake.
struct JarvisCore: View {
    var active: Bool
    var excited: Bool
    @State private var bob = false
    @State private var breathe = false

    var body: some View {
        Group {
            if let path = Bundle.main.path(forResource: "jarvis-orb", ofType: "png"),
               let ui = UIImage(contentsOfFile: path) {
                Image(uiImage: ui).resizable().scaledToFit()
            } else {
                Circle().fill(RadialGradient(colors: [.white, .cyan, .blue],
                                             center: .center, startRadius: 2, endRadius: 90))
            }
        }
        .clipShape(Circle())
        .overlay(Circle().stroke(Color(red: 0.75, green: 0.94, blue: 1).opacity(0.55), lineWidth: 1.5))
        .shadow(color: Color(red: 0, green: 0.75, blue: 1).opacity(active ? 0.9 : 0.25),
                radius: excited ? 34 : 16)
        .scaleEffect(excited ? 1.06 : (breathe ? 1.0 : 0.96))
        .offset(y: bob ? -6 : 6) // floating
        .animation(.spring(response: 0.45, dampingFraction: 0.55), value: excited)
        .animation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true), value: bob)
        .animation(.easeInOut(duration: excited ? 0.55 : 1.6).repeatForever(autoreverses: true), value: breathe)
        .onAppear { bob = true; breathe = true }
    }
}

/// Picture-in-Picture floating core (video-call style custom content).
/// This is the only Apple-sanctioned "pop up in the corner over other apps".
final class PiPController: NSObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPController()
    private var controller: AVPictureInPictureController?
    private var sourceView: UIView?

    @MainActor func start(engine: JarvisEngine) {
        guard controller?.isPictureInPictureActive != true,
              AVPictureInPictureController.isPictureInPictureSupported(),
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = scene.windows.first else { return }

        let host = UIHostingController(rootView: OrbView(engine: engine))
        let pipVC = AVPictureInPictureVideoCallViewController()
        pipVC.preferredContentSize = CGSize(width: 100, height: 100) // small, top corner
        pipVC.addChild(host)
        pipVC.view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: pipVC.view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: pipVC.view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: pipVC.view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: pipVC.view.bottomAnchor),
        ])
        host.didMove(toParent: pipVC)

        // Invisible anchor view in the app window for the PiP source.
        let anchor = UIView(frame: CGRect(x: window.bounds.width - 118, y: 54, width: 118, height: 118))
        anchor.alpha = 0.02
        window.addSubview(anchor)
        sourceView = anchor

        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: anchor, contentViewController: pipVC)
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip
        pip.startPictureInPicture()
    }
}

/// The floating corner orb. Brightens and pulses when Jarvis wakes, thinks,
/// or speaks — the conversation itself is voice-only, in whatever app you are in.
struct OrbView: View {
    @ObservedObject var engine: JarvisEngine
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                JarvisCore(active: engine.state != .off,
                           excited: engine.state == .awake || engine.state == .speaking
                                    || engine.state == .thinking)
                    .frame(width: min(geo.size.width, geo.size.height),
                           height: min(geo.size.width, geo.size.height))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
