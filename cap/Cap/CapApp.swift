import SwiftUI

@main
struct CapApp: App {
    @StateObject private var store = CapStore()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .onAppear { SelfTest.runIfRequested() }
        }
    }
}

enum CapTheme {
    // CapCut-style palette (his 2026-12-29 first-look verdict:
    // "Cap is blue"): near-black background, neutral dark-gray
    // cards/sheets, white primary, gray secondary, and the
    // signature teal used sparingly (New project, Export, FREE
    // badges, selection, slider tint). No blue/purple washes.
    static let background = Color(red: 0.04, green: 0.04, blue: 0.04)
    static let panel = Color(red: 0.11, green: 0.11, blue: 0.11)
    static let panelLight = Color(red: 0.17, green: 0.17, blue: 0.17)
    static let sheet = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let accent = Color(red: 0, green: 0.76, blue: 0.80)  // #00C2CB
    static let textDim = Color(white: 0.58)
    static let clipTrack = Color(white: 0.23)
}

struct RootView: View {
    @EnvironmentObject var store: CapStore
    @State private var inEditor = false
    @State private var tab = 0
    @State private var initialTool: CapTool? = nil
    @State private var initialImportPhotos = false
    @State private var searchText = ""
    @State private var searching = false
    // Rename target: nil = closed, "" fileName = current project.
    @State private var renameFileName: String? = nil
    @State private var renameText = ""
    @State private var pendingDelete: SavedProjectInfo? = nil

    var body: some View {
        Group {
            if inEditor {
                EditorView(onClose: { inEditor = false; initialTool = nil
                                      initialImportPhotos = false },
                           initialTool: initialTool,
                           initialImportPhotos: initialImportPhotos)
            } else {
                home
            }
        }
        .background(CapTheme.background.ignoresSafeArea())
        .foregroundColor(.white)
    }

    // MARK: Home / start screen (familiar layout, own branding)
    private var home: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if searching {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(CapTheme.textDim)
                            TextField("Search projects", text: $searchText)
                                .textFieldStyle(.plain)
                                .autocorrectionDisabled()
                            if !searchText.isEmpty {
                                Button { searchText = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(CapTheme.textDim)
                                }
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(CapTheme.panel)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    newProjectButton
                    quickActions
                    templatesRow
                    projectsSection
                    Spacer(minLength: 30)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }
            if !store.status.isEmpty {
                // Tap to dismiss; status otherwise lingered forever.
                Button { store.status = "" } label: {
                    Text(store.status).font(.caption)
                        .foregroundColor(CapTheme.accent)
                        .padding(.vertical, 6)
                }
            }
            bottomNav
        }
        .onAppear { store.refreshSaved() }
        .alert("Rename project", isPresented: Binding(
            get: { renameFileName != nil },
            set: { if !$0 { renameFileName = nil } })) {
            TextField("Project name", text: $renameText)
            Button("Cancel", role: .cancel) { renameFileName = nil }
            Button("Rename") {
                if let fileName = renameFileName {
                    if fileName.isEmpty {
                        store.renameCurrent(renameText)
                    } else if let info = store.savedProjects.first(
                        where: { $0.fileName == fileName }) {
                        store.renameSaved(info, to: renameText)
                    }
                }
                renameFileName = nil
            }
            .disabled(normalizedProjectName(renameText) == nil)
        }
        // Home delete was one tap with no undo; the Project sheet
        // already confirmed, home now matches it.
        .confirmationDialog(
            "Delete saved project?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            if let info = pendingDelete {
                Button("Delete \(info.name)", role: .destructive) {
                    store.deleteSaved(info)
                    pendingDelete = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("This deletes the saved edit file. It can't be undone.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            // Own logo mark: black rounded square, white scissors.
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.white.opacity(0.35), lineWidth: 1))
                    .frame(width: 38, height: 38)
                Image(systemName: "scissors")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.white)
            }
            Text("Cap").font(.system(size: 30, weight: .heavy))
            Spacer()
            // These were dead icons; every header control works now.
            Button {
                searching.toggle()
                if !searching { searchText = "" }
            } label: {
                Image(systemName: "magnifyingglass").font(.title3)
                    .foregroundColor(searching ? CapTheme.accent : .white)
            }
            Button {
                store.status = "No notifications — Cap is fully local"
            } label: {
                Image(systemName: "bell").font(.title3)
                    .foregroundColor(.white)
            }
            Button {
                if store.project.hasContent {
                    initialTool = .project; inEditor = true
                } else {
                    store.status = "Settings live in Project / Canvas inside the editor"
                }
            } label: {
                Image(systemName: "gearshape").font(.title3)
                    .foregroundColor(.white)
            }
        }
    }

    private var newProjectButton: some View {
        Button {
            if store.newProject() { inEditor = true }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "plus")
                    .font(.system(size: 26, weight: .bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("New project").font(.title3.bold())
                    Text("Everything free · no watermark")
                        .font(.caption).opacity(0.85)
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
            .foregroundColor(.black)
            .padding(.horizontal, 20).padding(.vertical, 20)
            .background(CapTheme.accent)
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    private var quickActions: some View {
        HStack(spacing: 10) {
            // Photo editor starts a photo project: new project +
            // picker importing as a MAIN clip. It used to open the
            // Overlay tool on the current project, so the photo
            // landed as a PiP over nothing (duration 0, unexportable).
            quickAction("photo.on.rectangle", "Photo editor") {
                guard store.newProject() else { return }
                initialTool = nil
                initialImportPhotos = true
                store.status = "Pick a photo or video to edit"
                inEditor = true
            }
            quickAction("wand.and.stars", "Auto captions", tool: .captions)
            quickAction("textformat", "Text templates", tool: .text)
            quickAction("music.note", "Sounds", tool: .audio)
        }
    }
    private func quickAction(_ icon: String, _ title: String,
                             tool: CapTool) -> some View {
        quickAction(icon, title) {
            // Captions/text/sounds need a main clip to land on:
            // with none, project duration is 0 and export is
            // blocked, so route to adding a clip first instead of
            // stranding the user in a tool that cannot finish.
            if store.project.clips.isEmpty {
                // No tool sheet: the editor's empty state has the
                // Add video/photo buttons (Edit sheet has none).
                initialTool = nil
                store.status = "Add a clip first — then \(title)"
            } else {
                initialTool = tool
            }
            inEditor = true
        }
    }
    private func quickAction(_ icon: String, _ title: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 22))
                    .foregroundColor(CapTheme.accent)
                Text(title).font(.caption2).multilineTextAlignment(.center)
                    .foregroundColor(.white)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(CapTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    private var templatesRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Templates").font(.headline)
                Spacer()
                Text("All free").font(.caption).foregroundColor(CapTheme.accent)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    templateCard("Beat Cut", "metronome",
                                 [Color(white: 0.32), Color(white: 0.12)])
                    templateCard("Glow Edit", "sparkles",
                                 [Color(white: 0.45), Color(white: 0.18)])
                    templateCard("Caption Style", "captions.bubble",
                                 [Color(white: 0.26), Color(white: 0.08)])
                    templateCard("Velocity", "gauge.with.dots.needle.67percent",
                                 [Color(white: 0.38), Color(white: 0.15)])
                    templateCard("Cinematic", "film",
                                 [Color(white: 0.20), Color.black])
                }
            }
        }
    }
    private func templateCard(_ title: String, _ icon: String, _ colors: [Color]) -> some View {
        Button {
            guard store.newProject() else { return }
            store.project.name = title
            store.project.pendingTemplate = title
            if title == "Cinematic" { store.project.ratio = .landscape }
            store.save()
            store.status = "Template \(title) saved — add clips, then Project → Templates"
            inEditor = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: colors,
                                             startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                        .frame(width: 118, height: 158)
                    Image(systemName: icon)
                        .font(.system(size: 34))
                        .foregroundColor(.white.opacity(0.92))
                    VStack {
                        Spacer()
                        HStack {
                            Text("FREE").font(.caption2.bold())
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(CapTheme.accent)
                                .foregroundColor(.black)
                                .clipShape(Capsule())
                            Spacer()
                        }
                        .padding(8)
                    }
                    .frame(width: 118, height: 158)
                }
                Text(title).font(.subheadline).foregroundColor(.white)
            }
        }
    }

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Projects").font(.headline)
                Spacer()
                if store.project.hasContent {
                    Button("Continue editing") { inEditor = true }
                        .font(.caption.bold()).foregroundColor(CapTheme.accent)
                }
            }
            if !store.project.hasContent && store.savedProjects.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "film.stack")
                        .font(.largeTitle).foregroundColor(CapTheme.textDim)
                    Text("No projects yet")
                        .foregroundColor(CapTheme.textDim)
                    Text("Tap New project to start your first edit")
                        .font(.caption).foregroundColor(CapTheme.textDim)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
                .background(CapTheme.panel)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            } else {
                let showCurrent = store.project.hasContent
                    && projectNameMatches(store.project.name,
                                          query: searchText)
                // Current project already has its own row above; its
                // saved file would duplicate it here.
                let saved = store.savedProjects.filter {
                    $0.fileName != "saved-\(store.project.id.uuidString).json"
                        && projectNameMatches($0.name, query: searchText)
                }
                if showCurrent {
                    projectRow(name: store.project.name,
                               detail: "\(store.project.clips.count) clips · \(timeText(store.project.duration)) · \(store.project.ratio.rawValue) · editing now") {
                        inEditor = true
                    } menu: {
                        Button { inEditor = true } label: {
                            Label("Continue editing", systemImage: "play.fill")
                        }
                        Button {
                            renameText = store.project.name
                            renameFileName = ""
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button {
                            store.duplicateCurrent()
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                    }
                }
                ForEach(saved) { info in
                    projectRow(name: info.name, detail: info.detail) {
                        if store.openSaved(info) { inEditor = true }
                    } menu: {
                        Button {
                            if store.openSaved(info) { inEditor = true }
                        } label: {
                            Label("Open", systemImage: "play.fill")
                        }
                        Button {
                            renameText = info.name
                            renameFileName = info.fileName
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button { store.duplicateSaved(info) } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        Button(role: .destructive) {
                            pendingDelete = info
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
                if !showCurrent && saved.isEmpty {
                    Text("No projects match “\(searchText)”")
                        .font(.caption).foregroundColor(CapTheme.textDim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
        }
    }
    private func projectRow<MenuContent: View>(
        name: String, detail: String,
        action: @escaping () -> Void,
        @ViewBuilder menu: () -> MenuContent) -> some View {
        HStack(spacing: 14) {
            Button(action: action) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(LinearGradient(
                                colors: [CapTheme.clipTrack, Color(white: 0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing))
                            .frame(width: 54, height: 72)
                        Image(systemName: "play.fill")
                            .foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.subheadline.bold())
                            .foregroundColor(.white).lineLimit(1)
                        Text(detail).font(.caption)
                            .foregroundColor(CapTheme.textDim)
                    }
                    Spacer()
                }
            }
            // The ellipsis was a dead icon; it opens the row menu
            // (rename/duplicate/delete were long-press only).
            Menu {
                menu()
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundColor(CapTheme.textDim)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(12)
        .background(CapTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var bottomNav: some View {
        HStack {
            navItem(0, "scissors", "Edit")
            navItem(1, "square.grid.2x2", "Templates")
            navItem(2, "plus.circle.fill", "Create")
            navItem(3, "tray", "Inbox")
            navItem(4, "person.crop.circle", "Me")
        }
        .padding(.top, 10).padding(.bottom, 6)
        .background(CapTheme.background)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }
    private func navItem(_ index: Int, _ icon: String, _ title: String) -> some View {
        Button {
            // Home is the Edit tab; Templates/Inbox/Me are actions,
            // not screens, so the highlight must not claim otherwise.
            tab = 0
            if index == 2, store.newProject() { inEditor = true }
            if index == 0, store.project.hasContent { inEditor = true }
            if index == 1 {
                if store.project.hasContent {
                    initialTool = .project; inEditor = true
                } else {
                    store.status = "Pick a template above to start"
                }
            }
            if index == 3 { store.status = "Inbox is empty — Cap is fully local" }
            if index == 4 { store.status = "Everything in Cap is free, no account" }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: index == 2 ? 30 : 21,
                                  weight: tab == index ? .bold : .regular))
                    .foregroundColor(index == 2 ? CapTheme.accent
                                     : (tab == index ? .white : CapTheme.textDim))
                Text(title).font(.caption2)
                    .foregroundColor(tab == index ? .white : CapTheme.textDim)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func timeText(_ t: Double) -> String {
        let secs = Int(min(max(t.isFinite ? t : 0, 0), 359999))
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }
}
