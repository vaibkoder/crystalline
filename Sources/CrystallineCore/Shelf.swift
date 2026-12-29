import Foundation

/// A JSON file of separate entries: either `{"key": entry}` or `[{"id": "key", …}]`.
///
/// Saving reads the file again and changes only the entries it was given. So entries this version
/// can't read, and changes made by another running copy, stay in the file.
public struct Shelf: Sendable {
    public let url: URL
    let isList: Bool
    public init(_ url: URL, list: Bool = false) { self.url = url; isList = list }

    public struct Contents<T> {
        public var items: [(key: String, value: T)] = []
        /// Entries that exist but couldn't be read. They stay in the file.
        public var unread = 0
        /// Where a file that wasn't usable at all has been moved.
        public var setAside: URL?
    }

    private struct Damaged: Error {}

    private func raw() throws -> [(key: String, value: Any)] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let top = try? JSONSerialization.jsonObject(with: Data(contentsOf: url) as Data)
        if top == nil { _ = try Data(contentsOf: url) }        // no permission is not the same as damaged
        if isList, let l = top as? [Any] { return l.enumerated().map { ((($1 as? [String: Any])?["id"] as? String) ?? "?\($0)", $1) } }
        if !isList, let d = top as? [String: Any] { return d.map { ($0.key, $0.value) } }
        throw Damaged()
    }

    private func moveAside() throws -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let to = url.deletingLastPathComponent().appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) damaged \(f.string(from: Date())).json")
        try FileManager.default.moveItem(at: url, to: to)
        return to
    }

    /// Everything readable. A file that isn't usable JSON is moved aside, never overwritten,
    /// unless `lookOnly` is set, which changes nothing on disk.
    public func load<T: Decodable>(_: T.Type, lookOnly: Bool = false) throws -> Contents<T> {
        var out = Contents<T>()
        let entries: [(key: String, value: Any)]
        do { entries = try raw() } catch is Damaged {
            if !lookOnly { out.setAside = try moveAside() }
            return out
        }
        for e in entries {
            if let d = try? JSONSerialization.data(withJSONObject: e.value, options: .fragmentsAllowed), let v = try? JSONDecoder().decode(T.self, from: d) { out.items.append((e.key, v)) }
            else { out.unread += 1 }
        }
        return out
    }

    /// Adds or replaces the given entries; nil removes one.
    public func save<T: Encodable>(_ changes: [(key: String, value: T?)]) throws {
        var all: [(key: String, value: Any)]
        do { all = try raw() } catch is Damaged { _ = try moveAside(); all = [] }
        for c in changes {
            let i = all.firstIndex { $0.key == c.key }
            guard let v = c.value else { if let i { all.remove(at: i) }; continue }
            let new = try JSONSerialization.jsonObject(with: JSONEncoder().encode(v), options: .fragmentsAllowed)
            if let i { all[i].value = new } else { all.append((c.key, new)) }
        }
        let top: Any = isList ? all.map(\.value) : Dictionary(all.map { ($0.key, $0.value) }) { $1 }
        try JSONSerialization.data(withJSONObject: top, options: .sortedKeys).write(to: url, options: .atomic)
    }
}

public extension String {
    /// Usable as a file name: film names are the user's own and may contain anything.
    var fileSafe: String {
        String(components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-").prefix(120))
    }
    /// One line that can't move the cursor or recolour a terminal.
    var plainLine: String { components(separatedBy: .controlCharacters).joined(separator: " ") }
}

extension Comparable {
    func held(_ r: ClosedRange<Self>) -> Self { min(r.upperBound, max(r.lowerBound, self)) }
}

public extension URL {
    /// Whether both lead to one file, through links and different capitals too.
    func isSameFile(as other: URL) -> Bool {
        let a = resolvingSymlinksInPath(), b = other.resolvingSymlinksInPath()
        if a.path == b.path { return true }
        guard let x = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let y = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else { return false }
        return x.isEqual(y)
    }
}
