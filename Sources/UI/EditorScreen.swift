import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct EditorScreen: View {
    @StateObject private var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var photos: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showAdd = false
    @State private var showExport = false
    @State private var showCaptions = false
    @State private var showCreate = false
    @State private var place = EditorModel.Place.main
    @State private var audioOnly = false

    init(project: Project) { _model = StateObject(wrappedValue: EditorModel(project: project)) }
    init(model: EditorModel) { _model = StateObject(wrappedValue: model) }

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height
            VStack(spacing: 0) {
                topBar
                if wide {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) { PreviewView(model: model, clock: model.clock); TransportBar(model: model, clock: model.clock) }
                        if let p = model.panel { PanelView(model: model, clock: model.clock, panel: p).frame(width: min(380, g.size.width * 0.42)) }
                    }
                    TimelineView_(model: model, onAdd: { place = .main; showAdd = true }).frame(height: max(96, g.size.height * 0.3))
                    toolbar
                } else {
                    PreviewView(model: model, clock: model.clock)
                    TransportBar(model: model, clock: model.clock)
                    TimelineView_(model: model, onAdd: { place = .main; showAdd = true }).frame(height: model.panel == nil ? max(170, g.size.height * 0.28) : 112)
                    if let p = model.panel { PanelView(model: model, clock: model.clock, panel: p).frame(height: min(320, g.size.height * 0.38)) } else { toolbar }
                }
            }
        }
        .background(Suite.background.ignoresSafeArea())
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .overlay(alignment: .top) { if let t = model.toast { Text(t).font(.footnote.weight(.semibold)).multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 9).background(.ultraThinMaterial, in: Capsule()).padding(.top, 56).padding(.horizontal, 20).allowsHitTesting(false) } }
        .overlay { if let b = model.busy {
            ZStack { Color.black.opacity(0.35).ignoresSafeArea()
                VStack(spacing: 10) { if let v = model.busyProgress { ProgressView(value: v).frame(width: 150) } else { ProgressView() }; Text(b).font(Suite.mono(12)) }.padding(22).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)) }
        } }
        .statusBarHidden()
        .confirmationDialog(place == .main ? "Add to the main track" : "Add as a layer", isPresented: $showAdd, titleVisibility: .visible) {
            Button("Photos & videos") { showPhotos = true }
            Button("Files") { audioOnly = false; showFiles = true }
            if place == .main { Button("Plain colour") { model.addSolid() } }
            Button("AI Create") { showCreate = true }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photos, maxSelectionCount: 30, selectionBehavior: .ordered, matching: .any(of: [.videos, .images]), preferredItemEncoding: .current)
        .onChange(of: photos) { items in if !items.isEmpty { load(items); photos = [] } }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: audioOnly ? [.audio, .movie] : [.movie, .image, .audio], allowsMultipleSelection: true) { r in
            switch r { case .success(let u): model.importFiles(u, on: place); case .failure(let e): model.say(e.localizedDescription) }
        }
        .sheet(isPresented: $showExport) { ExportSheet(model: model) }
        .sheet(isPresented: $showCaptions) { CaptionSheet(model: model) }
        .sheet(isPresented: $showCreate) { CreateSheet(model: model) }
        .sheet(item: Binding(get: { model.shareURL.map(SharedFile.init) }, set: { model.shareURL = $0?.url })) { ShareSheet(items: [$0.url]) }
        .onChange(of: phase) { p in if p != .active { model.pause(); model.saveNow() } }
    }

    private func load(_ items: [PhotosPickerItem]) {
        let w = place
        model.run("Importing…") {
            for (i, it) in items.enumerated() {
                model.busyProgress = Double(i) / Double(items.count)
                guard let f = try await it.loadTransferable(type: PickedFile.self) else { model.say("One item couldn't be loaded from Photos."); continue }
                let n = try model.media.add(f.url, move: true)
                await model.place(n, title: f.url.deletingPathExtension().lastPathComponent, on: w)
                if let c = model.clip, w == .main { model.seek(c.end) }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 7) {
            Button { saveCover(); model.close(); dismiss() } label: { Image(systemName: "chevron.left") }.buttonStyle(SuiteKeyStyle(width: 38, height: 32)).accessibilityLabel("Back to projects")
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(SuiteKeyStyle(width: 36, height: 32)).disabled(model.undoStack.isEmpty).opacity(model.undoStack.isEmpty ? 0.4 : 1).accessibilityLabel("Undo")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }.buttonStyle(SuiteKeyStyle(width: 36, height: 32)).disabled(model.redoStack.isEmpty).opacity(model.redoStack.isEmpty ? 0.4 : 1).accessibilityLabel("Redo")
            Text(model.project.name).font(Suite.mono(12, .semibold)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).frame(maxWidth: .infinity)
            Button { model.pause(); showCreate = true } label: { HStack(spacing: 4) { Image(systemName: "sparkles"); Text("CREATE").font(Suite.mono(10, .bold)) } }.buttonStyle(SuiteKeyStyle(lit: Suite.amber, width: 86, height: 32)).accessibilityLabel("AI Create")
            Button { model.pause(); showExport = true } label: { Text("EXPORT").font(Suite.mono(11, .bold)) }.buttonStyle(SuiteKeyStyle(lit: Suite.cyan, width: 70, height: 32)).disabled(model.project.isEmpty)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func saveCover() {
        guard !model.project.isEmpty, let b = model.built else { return }
        let p = model.project, m = model.media
        Task.detached {
            let k = 400 / Double(max(p.width, p.height))
            if let cg = try? await Exporter.frame(p, media: m, built: b, at: min(1, p.duration / 3), size: CGSize(width: Double(p.width) * k, height: Double(p.height) * k)) {
                try? UIImage(cgImage: cg).jpegData(compressionQuality: 0.8)?.write(to: ProjectLibrary.cover(p.id))
                await MainActor.run { ProjectLibrary.shared.reload() }
            }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if let c = model.clip { clipTools(c) } else { projectTools }
            }.padding(.horizontal, 10)
        }
        .frame(height: 62)
        .background(Suite.panel)
    }

    private func tool(_ name: String, _ icon: String, _ tint: Color = .white.opacity(0.85), _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            VStack(spacing: 5) { Image(systemName: icon).font(.system(size: 18)).frame(height: 22); Text(name).font(.system(size: 10, weight: .medium)).lineLimit(1) }
                .foregroundStyle(tint).frame(minWidth: 56).frame(height: 54).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var projectTools: some View {
        tool("Add", "plus.rectangle.fill", Suite.cyan) { place = .main; showAdd = true }
        tool("Split", "scissors") { model.split() }
        tool("Layer", "square.stack.3d.up") { place = .layer; showAdd = true }
        tool("Text", "textformat") { model.addText() }
        tool("Captions", "captions.bubble") { model.pause(); showCaptions = true }
        tool("Music", "music.note") { place = .layer; audioOnly = true; showFiles = true }
        tool("Voice", "mic") { model.panel = .voice }
        tool("Mixer", "slider.vertical.3") { model.panel = .mixer }
        Group {
            frameMenu
            tool("Jog", "dial.medium") { model.panel = .jog }
            tool("Adjust all", "camera.filters") { model.addAdjustment() }
            tool("Marker", "bookmark") { model.edit { $0.toggleMarker(at: model.time) } }
            tool("Canvas", "aspectratio") { model.panel = .canvas }
            if model.clipboard != nil { tool("Paste", "doc.on.clipboard") { model.paste() } }
        }
    }

    private var frameMenu: some View {
        Menu {
            Button { model.frame(.copy) } label: { Label("Copy frame", systemImage: "doc.on.doc") }
            Button { model.frame(.copyOriginal) } label: { Label("Copy original, no edits", systemImage: "doc.on.doc.fill") }
            Button { model.frame(.freeze) } label: { Label("Freeze here", systemImage: "snowflake") }
            Button { model.frame(.layer) } label: { Label("Add as a layer", systemImage: "square.stack.3d.up") }
            Section("Save to Photos") {
                Button("PNG") { model.frame(.png) }
                Button("HEIF") { model.frame(.heif) }
                Button("JPEG") { model.frame(.jpeg) }
            }
            Button { model.frame(.share) } label: { Label("Share", systemImage: "square.and.arrow.up") }
        } label: {
            VStack(spacing: 5) { Image(systemName: "camera.aperture").font(.system(size: 18)).frame(height: 22); Text("Frame").font(.system(size: 10, weight: .medium)) }.foregroundStyle(Suite.amber).frame(minWidth: 56).frame(height: 54)
        }
    }

    private static let info: [Panel: (String, String)] = [
        .transform: ("Position", "arrow.up.left.and.arrow.down.right"), .crop: ("Crop", "crop"), .color: ("Colour", "camera.filters"), .effects: ("Effects", "wand.and.stars"), .mask: ("Mask", "circle.dashed"),
        .key: ("Key", "person.crop.rectangle"), .blend: ("Blend", "circle.lefthalf.filled"), .animate: ("Animate", "sparkles.rectangle.stack"), .transition: ("Transition", "arrow.left.arrow.right"),
        .speed: ("Speed", "gauge.with.needle"), .volume: ("Volume", "speaker.wave.2"), .text: ("Edit text", "character.cursor.ibeam"), .length: ("Length", "timer"), .solid: ("Fill", "paintpalette")]

    @ViewBuilder private func clipTools(_ c: Clip) -> some View {
        tool("Split", "scissors", Suite.amber) { model.split() }
        tool("Cut left", "arrow.right.to.line") { model.trimToPlayhead(.start) }
        tool("Cut right", "arrow.left.to.line") { model.trimToPlayhead(.end) }
        tool("Delete", "trash", Suite.red) { model.delete() }
        ForEach(model.panels(for: c)) { p in if let i = Self.info[p] { tool(i.0, i.1) { model.panel = p } } }
        frameMenu
        Group {
            tool("Duplicate", "plus.square.on.square") { model.duplicate() }
            tool("Copy", "doc.on.doc") { model.copyClip() }
            if model.clipboard != nil { tool("Paste look", "paintbrush") { model.pasteLook() } }
            if c.kind == .video || c.kind == .image || c.kind == .solid { tool(model.project.find(c.id)?.track == 0 ? "To layer" : "To main", "arrow.up.arrow.down") { model.edit { $0.switchLayer(c.id) } } }
            if model.project.find(c.id)?.track != 0 { tool("Close gap", "arrow.left.and.line.vertical.and.arrow.right") { model.delete(ripple: true) } }
            tool(model.project.track(of: c.id)?.locked == true ? "Unlock" : "Lock track", "lock") { if let r = model.project.find(c.id) { model.edit { $0.tracks[r.track].locked.toggle() } } }
        }
    }
}

/// Timecode, transport and zoom.
struct TransportBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var clock: PlayClock
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(clockText(clock.time, model.project.fps)).font(Suite.mono(17, .semibold)).foregroundStyle(Suite.amber).shadow(color: Suite.amber.opacity(0.5), radius: 3)
                Text(clockText(model.project.duration, model.project.fps)).font(Suite.mono(10)).foregroundStyle(Suite.amber.opacity(0.55))
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 9).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 6).fill(Suite.lcd).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black, lineWidth: 2)))
            Spacer(minLength: 0)
            Button { model.step(-1) } label: { Image(systemName: "backward.frame.fill") }.buttonStyle(SuiteKeyStyle(width: 38, height: 36)).accessibilityLabel("Back one frame")
            Button { model.togglePlay() } label: { Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 17, weight: .bold)) }.buttonStyle(SuiteKeyStyle(lit: model.isPlaying ? Suite.cyan : nil, width: 54, height: 36)).accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            Button { model.step(1) } label: { Image(systemName: "forward.frame.fill") }.buttonStyle(SuiteKeyStyle(width: 38, height: 36)).accessibilityLabel("Forward one frame")
            Button { model.pps = min(max((UIScreen.main.bounds.width - 60) / max(1, model.project.duration), 3), 900) } label: { Image(systemName: "arrow.left.and.right.square") }.buttonStyle(SuiteKeyStyle(width: 38, height: 36)).accessibilityLabel("Fit timeline")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Suite.background)
    }
}

/// A photo or video picked from Photos, delivered as a file.
struct PickedFile: Transferable {
    let url: URL
    private static func take(_ r: ReceivedTransferredFile) throws -> PickedFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let d = dir.appendingPathComponent(r.file.lastPathComponent)
        try FileManager.default.copyItem(at: r.file, to: d)
        return PickedFile(url: d)
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { try take($0) }
        FileRepresentation(contentType: .image) { SentTransferredFile($0.url) } importing: { try take($0) }
    }
}
