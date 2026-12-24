import SwiftUI
import UniformTypeIdentifiers

/// Projects live in Files › On My iPhone › SnoopEdit › Projects, each with its own copy of its media.
@MainActor
final class ProjectLibrary: ObservableObject {
    static let shared = ProjectLibrary()
    nonisolated static let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Projects", isDirectory: true)
    @Published private(set) var projects: [Project] = []
    @Published private(set) var damaged = 0

    nonisolated static func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    nonisolated static func mediaFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("Media", isDirectory: true) }
    nonisolated static func cover(_ id: UUID) -> URL { folder(id).appendingPathComponent("cover.jpg") }

    func reload() {
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        var bad = 0
        projects = dirs.compactMap { d in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("project.json")) else { return nil }
            guard let p = try? ProjectFile.decode(data) else { bad += 1; return nil }
            return p
        }.sorted { $0.modified > $1.modified }
        damaged = bad
    }

    nonisolated static func save(_ p: Project) throws {
        try FileManager.default.createDirectory(at: mediaFolder(p.id), withIntermediateDirectories: true)
        try ProjectFile.encode(p).write(to: folder(p.id).appendingPathComponent("project.json"), options: .atomic)
    }

    func delete(_ p: Project) { try? FileManager.default.removeItem(at: Self.folder(p.id)); reload() }

    func rename(_ p: Project, _ name: String) {
        var n = p; n.name = name.trimmingCharacters(in: .whitespaces)
        guard !n.name.isEmpty else { return }
        try? Self.save(n); reload()
    }

    func duplicate(_ p: Project) throws {
        var n = p; n.id = UUID(); n.name += " copy"; n.created = Date(); n.modified = Date()
        try FileManager.default.copyItem(at: Self.folder(p.id), to: Self.folder(n.id))
        try Self.save(n); reload()
    }
}
