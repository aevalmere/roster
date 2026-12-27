import SwiftUI

/// How you have organized your sessions. These are labels kept by this app;
/// the conversations themselves are never moved, renamed or changed.
struct Library: Codable, Equatable {
    struct Group: Codable, Hashable, Identifiable { var id = UUID(); var name: String }
    struct Folder: Codable, Hashable, Identifiable { var id = UUID(); var name: String; var section: UUID? }
    struct Category: Codable, Hashable, Identifiable {
        var id = UUID(); var name: String; var color: Int
        static let colors: [(name: String, color: Color)] = [
            ("Blue", .blue), ("Green", .green), ("Orange", .orange), ("Red", .red), ("Purple", .purple), ("Teal", .teal), ("Gray", .gray)]
        var tint: Color { Self.colors[((color % Self.colors.count) + Self.colors.count) % Self.colors.count].color }
    }
    var names: [String: String] = [:]
    var pinned: Set<String> = []
    var archived: Set<String> = []
    var sections: [Group] = []
    var folders: [Folder] = []
    var categories: [Category] = []
    var filed: [String: UUID] = [:]
    var tagged: [String: Set<UUID>] = [:]

    func folders(in section: UUID?) -> [Folder] { folders.filter { $0.section == section } }
    func categories(of sid: String) -> [Category] {
        guard let t = tagged[sid] else { return [] }
        return categories.filter { t.contains($0.id) }
    }

    /// Pins or archives all of them, or undoes it when all of them already are.
    mutating func togglePin(_ ids: Set<String>) { toggle(\.pinned, ids) }
    mutating func toggleArchive(_ ids: Set<String>) { toggle(\.archived, ids) }
    private mutating func toggle(_ key: WritableKeyPath<Library, Set<String>>, _ ids: Set<String>) {
        if ids.isSubset(of: self[keyPath: key]) { self[keyPath: key].subtract(ids) } else { self[keyPath: key].formUnion(ids) }
    }
    mutating func file(_ ids: Set<String>, in folder: UUID?) { for i in ids { filed[i] = folder } }
    mutating func toggle(_ category: UUID, on ids: Set<String>) {
        let all = ids.allSatisfy { tagged[$0]?.contains(category) == true }
        for i in ids {
            var t = tagged[i] ?? []
            if all { t.remove(category) } else { t.insert(category) }
            tagged[i] = t.isEmpty ? nil : t
        }
    }
    /// Empty puts the original title back.
    mutating func rename(_ sid: String, _ name: String) { names[sid] = name.isEmpty ? nil : name }
    mutating func removeFolder(_ id: UUID) { folders.removeAll { $0.id == id }; filed = filed.filter { $0.value != id } }
    mutating func removeSection(_ id: UUID) {
        sections.removeAll { $0.id == id }
        for i in folders.indices where folders[i].section == id { folders[i].section = nil }
    }
    mutating func removeCategory(_ id: UUID) {
        categories.removeAll { $0.id == id }
        tagged = tagged.compactMapValues { let t = $0.subtracting([id]); return t.isEmpty ? nil : t }
    }

    private static let key = "library"
    static func load() -> Library {
        guard let d = UserDefaults.standard.data(forKey: key) else { return Library() }
        if let l = try? JSONDecoder().decode(Library.self, from: d) { return l }
        UserDefaults.standard.set(d, forKey: key + "-unreadable")  // Never throw away what cannot be read.
        return Library()
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
}

/// Something waiting for a name.
enum Naming: Equatable {
    case newFolder(section: UUID?, sessions: Set<String>), folder(UUID)
    case newSection, section(UUID)
    case newCategory(sessions: Set<String>), category(UUID)
    case session(String)
    var title: String {
        switch self {
        case .newFolder: "New Folder"
        case .newSection: "New Section"
        case .newCategory: "New Category"
        case .folder: "Rename Folder"
        case .section: "Rename Section"
        case .category: "Rename Category"
        case .session: "Rename Session"
        }
    }
}

/// Calls back when files in these folders change, so the app does not have to keep looking.
final class Watcher {
    private var stream: FSEventStreamRef?
    private let changed: ([String]) -> Void

    init(_ paths: [String], changed: @escaping ([String]) -> Void) {
        self.changed = changed
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue().changed(list)
        }
        stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        if let stream { FSEventStreamSetDispatchQueue(stream, .main); FSEventStreamStart(stream) }
    }
    deinit { if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) } }
}
