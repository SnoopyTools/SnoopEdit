import SwiftUI

struct HomeView: View {
    @ObservedObject private var library = ProjectLibrary.shared
    @State private var open: Project?
    @State private var renaming: Project?
    @State private var deleting: Project?
    @State private var name = ""
    @State private var error: String?

    static let shapes: [(String, String, Int, Int)] = [("9:16", "TikTok, Reels, Shorts", 1080, 1920), ("16:9", "YouTube, TV", 1920, 1080), ("1:1", "Square", 1080, 1080),
                                                      ("4:5", "Instagram post", 1080, 1350), ("21:9", "Cinema", 2520, 1080)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SuiteLabel("New project")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Self.shapes, id: \.0) { s in
                                Button { create(s) } label: {
                                    VStack(spacing: 8) {
                                        let k = 44 / CGFloat(max(s.2, s.3))
                                        RoundedRectangle(cornerRadius: 3).stroke(Suite.amber, lineWidth: 2)
                                            .frame(width: CGFloat(s.2) * k, height: CGFloat(s.3) * k).frame(height: 48)
                                        Text(s.0).font(Suite.mono(14, .bold)).foregroundStyle(.white)
                                        Text(s.1).font(.system(size: 10)).foregroundStyle(Suite.label).multilineTextAlignment(.center).lineLimit(2).frame(height: 26)
                                    }
                                    .frame(width: 92).padding(.vertical, 12)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(Suite.panel).overlay(RoundedRectangle(cornerRadius: 10).stroke(Suite.hairline)))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    SuiteLabel("Your projects")
                    if library.projects.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "film.stack").font(.system(size: 40)).foregroundStyle(Suite.label)
                            Text("Nothing here yet").font(.headline)
                            Text("Pick a shape above to start. You can change it at any time.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                    if library.damaged > 0 {
                        Text("\(library.damaged) project file(s) couldn't be read. Their folders are still in Files › SnoopEdit › Projects.").font(.footnote).foregroundStyle(Suite.amber)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 14)], spacing: 16) {
                        ForEach(library.projects) { p in card(p) }
                    }
                }.padding()
            }
            .background(Suite.background.ignoresSafeArea())
            .navigationTitle("SnoopEdit")
            .onAppear { library.reload() }
            .fullScreenCover(item: $open, onDismiss: { library.reload() }) { EditorScreen(project: $0) }
            .onOpenURL { url in
                var p = Project(); p.name = url.deletingPathExtension().lastPathComponent
                do {
                    let n = try MediaStore(folder: ProjectLibrary.mediaFolder(p.id)).add(url)
                    try ProjectLibrary.save(p)
                    EditorModel.pendingImport = n
                    open = p
                } catch { self.error = error.localizedDescription }
            }
            .alert("Rename project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $name)
                Button("Save") { if let r = renaming { library.rename(r, name) } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
            .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete project", role: .destructive) { if let d = deleting { library.delete(d) } }
            } message: { Text("This removes the project and its copies of your media. Originals in Photos and Files aren't touched.") }
        }
    }

    private func create(_ s: (String, String, Int, Int)) {
        var p = Project()
        p.name = "Project \(library.projects.count + 1)"; p.width = s.2; p.height = s.3
        do { try ProjectLibrary.save(p); open = p } catch { self.error = error.localizedDescription }
    }

    private func card(_ p: Project) -> some View {
        Button { open = p } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    Color(white: 0.1)
                    if let i = UIImage(contentsOfFile: ProjectLibrary.cover(p.id).path) { Image(uiImage: i).resizable().scaledToFit() }
                    else { Image(systemName: "film").foregroundStyle(.secondary) }
                }
                .frame(height: 120).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 8))
                Text(p.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(clockText(p.duration, p.fps)) · \(String(p.width))×\(String(p.height))").font(Suite.mono(10)).foregroundStyle(Suite.label)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { name = p.name; renaming = p } label: { Label("Rename", systemImage: "pencil") }
            Button { do { try library.duplicate(p) } catch { self.error = error.localizedDescription } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
            Button(role: .destructive) { deleting = p } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

func clockText(_ t: Double, _ fps: Int) -> String {
    let f = Int((max(0, t) * Double(fps)).rounded())
    let s = f / fps
    return s >= 3600 ? String(format: "%d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, f % fps) : String(format: "%02d:%02d:%02d", s / 60, s % 60, f % fps)
}
