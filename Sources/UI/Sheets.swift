import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct SharedFile: Identifiable { let url: URL; var id: URL { url } }
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: Export

struct ExportSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ex.short") private var short = 1080
    @AppStorage("ex.codec") private var codec = VideoCodec.h264
    @AppStorage("ex.quality") private var quality = 0.6
    @State private var fps = 30
    @State private var progress: Double?
    @State private var exporter: Exporter?
    @State private var done: URL?
    @State private var error: String?
    @State private var saved = false
    @State private var share: SharedFile?

    private var settings: ExportSettings { ExportSettings(shortSide: short, fps: fps, codec: codec, quality: quality) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let done {
                        VideoPlayer(player: AVPlayer(url: done)).aspectRatio(CGFloat(model.project.width) / CGFloat(model.project.height), contentMode: .fit).frame(maxHeight: 380).frame(maxWidth: .infinity)
                        Text(ByteCountFormatter.string(fromByteCount: Int64((try? done.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file)).font(Suite.mono(12)).foregroundStyle(Suite.amber)
                        Button(saved ? "Saved to Photos" : "Save to Photos") {
                            Task { do { try await Exporter.saveToPhotos(done, video: true); saved = true } catch { self.error = error.localizedDescription } }
                        }.buttonStyle(SuiteKeyStyle(lit: Suite.cyan, height: 46)).disabled(saved)
                        Button("Share or save to Files") { share = SharedFile(url: done) }.buttonStyle(SuiteKeyStyle(height: 46))
                        Button("Export again") { self.done = nil; saved = false }.buttonStyle(SuiteKeyStyle(height: 40))
                    } else if let progress {
                        VStack(spacing: 14) {
                            Text("\(Int(progress * 100))%").font(Suite.mono(44, .bold)).foregroundStyle(Suite.amber)
                            ProgressView(value: progress).tint(Suite.amber)
                            Text("Keep SnoopEdit open until it finishes. iOS stops rendering if you switch apps.").font(.footnote).foregroundStyle(Suite.label).multilineTextAlignment(.center)
                            Button("Cancel") { exporter?.cancel() }.buttonStyle(SuiteKeyStyle(lit: Suite.red, height: 42))
                        }.padding(.top, 60)
                    } else {
                        SuiteLabel("Resolution")
                        KeyRow(items: [(720, "720p"), (1080, "1080p"), (1440, "2K"), (2160, "4K")], selection: $short, height: 40)
                        SuiteLabel("Frame rate")
                        KeyRow(items: [24, 25, 30, 50, 60].map { ($0, "\($0)") }, selection: $fps, height: 40)
                        SuiteLabel("Format")
                        KeyRow(items: VideoCodec.allCases.map { ($0, $0.rawValue) }, selection: $codec, height: 40)
                        Text(codec.note).font(.footnote).foregroundStyle(Suite.label)
                        if codec != .prores { SuiteSlider(label: "Quality", value: $quality, range: 0...1, reset: 0.6, text: { String(format: "%.0f%%", $0 * 100) }) }
                        let s = settings.size(model.project)
                        Text("\(String(Int(s.width)))×\(String(Int(s.height))) · \(clockText(model.project.duration, model.project.fps)) · about \(settings.megabytes(model.project) < 10 ? String(format: "%.1f", settings.megabytes(model.project)) : String(format: "%.0f", settings.megabytes(model.project))) MB")
                            .font(Suite.mono(11)).foregroundStyle(Suite.amber)
                        Button { start() } label: { Label("EXPORT", systemImage: "film") }.buttonStyle(SuiteKeyStyle(lit: Suite.cyan, height: 52))
                        Button("Export captions (.srt)") { dismiss(); model.exportSRT() }.buttonStyle(SuiteKeyStyle(height: 40))
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(Suite.red) }
                }.padding()
            }
            .background(Suite.background.ignoresSafeArea())
            .navigationTitle("Export").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(progress != nil) } }
        }
        .interactiveDismissDisabled(progress != nil)
        .onAppear { fps = model.project.fps }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
    }

    private func start() {
        model.pause(); error = nil; progress = 0; saved = false
        let e = Exporter(); exporter = e
        let p = model.project, s = settings, m = model.media
        let name = p.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).\(s.codec.ext)")
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try await e.export(p, media: m, settings: s, to: url) { v in Task { @MainActor in if progress != nil { progress = v } } } }.value
                done = url
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
            progress = nil; exporter = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

// MARK: Captions

struct CaptionSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var script = ""
    @State private var perLine = 5.0
    @State private var importSRT = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SuiteLabel("Tap along")
                    Text("Paste what's said. The video plays and you tap as each line starts.").font(.footnote).foregroundStyle(Suite.label)
                    TextEditor(text: $script).scrollContentBackground(.hidden).padding(6).frame(height: 170).background(RoundedRectangle(cornerRadius: 8).fill(Suite.lcd)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Suite.hairline)).accessibilityLabel("Script")
                    SuiteSlider(label: "Words a line", value: $perLine, range: 1...12, reset: 5, text: { "\(Int($0.rounded()))" })
                    let lines = CaptionTools.lines(script, limit: Int(perLine.rounded()))
                    HStack(spacing: 6) {
                        Button("Start tapping") { dismiss(); model.startTapping(lines) }.buttonStyle(SuiteKeyStyle(lit: Suite.amber, height: 44))
                        Button("Space evenly") {
                            dismiss()
                            let a = model.time, room = max(Double(lines.count) * 0.6, model.project.duration - a), each = room / Double(lines.count)
                            model.addCues(lines.enumerated().map { Cue(start: a + Double($0.offset) * each, end: a + Double($0.offset + 1) * each, text: $0.element) })
                        }.buttonStyle(SuiteKeyStyle(height: 44))
                    }.disabled(lines.isEmpty)
                    SuiteLabel("Files")
                    HStack(spacing: 6) {
                        Button("Import SRT / VTT") { importSRT = true }.buttonStyle(SuiteKeyStyle(height: 44))
                        Button("Export SRT") { dismiss(); model.exportSRT() }.buttonStyle(SuiteKeyStyle(height: 44))
                    }
                }.padding()
            }
            .background(Suite.background.ignoresSafeArea())
            .navigationTitle("Captions").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .fileImporter(isPresented: $importSRT, allowedContentTypes: [UTType(filenameExtension: "srt") ?? .plainText, UTType(filenameExtension: "vtt") ?? .plainText, .plainText]) { r in
                do {
                    let u = try r.get(), ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    let d = try Data(contentsOf: u)
                    dismiss()
                    model.addCues(CaptionTools.parse(String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)))
                } catch { model.say(error.localizedDescription) }
            }
        }
    }
}

// MARK: AI Create

struct CreateSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var kind = AIKind.image
    @State private var prompt = ""
    @State private var models: [AIModel] = []
    @State private var picked = AIModel.free
    @State private var seconds = 5.0
    @State private var voice = ""
    @State private var key = KeyStore.load()
    @State private var editingKey = false
    @State private var status: String?
    @State private var error: String?
    @State private var result: URL?
    @State private var job: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    KeyRow(items: AIKind.allCases.map { ($0, $0.rawValue) }, selection: $kind, height: 38)
                    TextField(kind.hint, text: $prompt, axis: .vertical).lineLimit(3...7).padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Suite.lcd)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Suite.hairline))
                    if kind != .image || !key.isEmpty { picker }
                    if kind == .video || kind == .music || kind == .sound { SuiteSlider(label: "Length", value: $seconds, range: kind == .music ? 5...120 : 2...10, reset: 5, text: { "\(Int($0.rounded()))s" }) }
                    if kind == .voice, !picked.voices.isEmpty {
                        Picker("Voice", selection: $voice) { ForEach(picked.voices, id: \.self) { Text($0).tag($0) } }
                    }
                    if needsKey {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(kind.rawValue) needs a Pollinations key. Images work without one.").font(.footnote).foregroundStyle(.white)
                            Button("Add my key") { editingKey = true }.buttonStyle(SuiteKeyStyle(lit: Suite.amber, height: 38))
                        }
                    }
                    if let status {
                        HStack(spacing: 10) { ProgressView(); Text(status).font(.footnote); Spacer(); Button("Stop") { job?.cancel(); self.status = nil } }
                    } else {
                        Button { create() } label: { Label("CREATE", systemImage: "sparkles") }.buttonStyle(SuiteKeyStyle(lit: Suite.cyan, height: 50))
                            .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || needsKey)
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(Suite.red) }
                    if let result { preview(result) }
                    Text("Your prompt is sent to pollinations.ai. Your clips and project never are.").font(.caption2).foregroundStyle(Suite.label)
                }.padding()
            }
            .background(Suite.background.ignoresSafeArea())
            .navigationTitle("AI Create").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { job?.cancel(); dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button { editingKey = true } label: { Image(systemName: key.isEmpty ? "key" : "key.fill") }.accessibilityLabel("API key") }
            }
            .sheet(isPresented: $editingKey) { KeySheet(key: $key) }
            .task(id: kind) { await load() }
        }
    }

    private var needsKey: Bool { key.isEmpty && kind != .image }

    @ViewBuilder private var picker: some View {
        if models.isEmpty { Text("Loading models…").font(.footnote).foregroundStyle(Suite.label) } else {
            HStack {
                Picker("Model", selection: $picked) {
                    ForEach(kind == .image ? [AIModel.free] + models : models) { m in Text(m.title + (m.paid ? " · paid" : "")).tag(m) }
                }.labelsHidden()
                Spacer()
                Text(picked.price).font(Suite.mono(10)).foregroundStyle(Suite.amber)
            }
        }
    }

    private func load() async {
        error = nil; models = []
        if kind == .image { picked = .free }
        do {
            let m = try await AIService.models(kind)
            guard !Task.isCancelled else { return }
            models = m
            if kind != .image, let f = m.first { picked = f }
        } catch is CancellationError {} catch { if kind != .image, (error as? URLError)?.code != .cancelled { self.error = "Couldn't load the list of models. Check your connection." } }
        voice = picked.voices.first ?? ""
    }

    private func create() {
        error = nil; result = nil; status = "Making your \(kind.rawValue.lowercased())…"
        let p = model.project, big = 1344.0 / Double(max(p.width, p.height))
        func eight(_ v: Int) -> Int { Int(Double(v) * big / 8) * 8 }
        let v = picked.voices.contains(voice) ? voice : picked.voices.first ?? ""
        let r = AIService.request(kind, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), model: picked, key: key, width: eight(p.width), height: eight(p.height),
                                  seconds: Int(seconds.rounded()), voice: v, seed: Int.random(in: 1...999_999))
        job = Task {
            do {
                while true {
                    do { result = try await AIService.create(r); break }
                    catch let w as AIService.Wait {
                        // The free service allows one picture every 45 seconds, so wait our turn.
                        for s in stride(from: Int(w.seconds) + 1, to: 0, by: -1) { status = "Free service: next picture in \(s)s"; try await Task.sleep(nanoseconds: 1_000_000_000) }
                        status = "Making your image…"
                    }
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            status = nil
        }
    }

    @ViewBuilder private func preview(_ u: URL) -> some View {
        if MediaStore.isImage(u) { if let i = UIImage(contentsOfFile: u.path) { Image(uiImage: i).resizable().scaledToFit().frame(maxHeight: 320).frame(maxWidth: .infinity) } }
        else { VideoPlayer(player: AVPlayer(url: u)).frame(height: MediaStore.isAudio(u) ? 80 : 260) }
        HStack(spacing: 6) {
            if !MediaStore.isAudio(u) { Button("Add to main") { add(u, .main) }.buttonStyle(SuiteKeyStyle(lit: Suite.cyan, height: 44)) }
            Button(MediaStore.isAudio(u) ? "Add to timeline" : "Add as layer") { add(u, .layer) }.buttonStyle(SuiteKeyStyle(lit: Suite.amber, height: 44))
        }
    }

    private func add(_ u: URL, _ w: EditorModel.Place) {
        do {
            let n = try model.media.add(u), t = "AI " + kind.rawValue.lowercased()
            Task { await model.place(n, title: t, on: w) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct KeySheet: View {
    @Binding var key: String
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var warning = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Pollinations API key", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Link("Get a key at enter.pollinations.ai", destination: URL(string: "https://enter.pollinations.ai")!)
                } footer: { Text("Stored in your iPhone's Keychain. Models marked paid use credit you've bought there; SnoopEdit never charges you.") }
                if !key.isEmpty { Button("Remove key", role: .destructive) { _ = KeyStore.save(""); key = ""; dismiss() } }
                if warning { Text("The Keychain isn't available here, so the key will be forgotten when you close SnoopEdit.").foregroundStyle(Suite.amber) }
            }
            .navigationTitle("API key").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") {
                    let k = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    key = k
                    if KeyStore.save(k) { dismiss() } else { warning = true }
                }.disabled(text.isEmpty) }
            }
        }
    }
}
