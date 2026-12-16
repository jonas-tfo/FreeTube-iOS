import Foundation

/// A folder of files that are addressed by arbitrary string keys
struct FileStore {
    private let folder: URL

    init(_ directory: FileManager.SearchPathDirectory, _ name: String) {
        folder = FileManager.default.urls(for: directory, in: .userDomainMask)[0].appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return folder.appendingPathComponent(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? "invalid")
    }

    /// Returns nil if the file doesn't exist. Other failures are thrown, so that
    /// an unreadable database isn't mistaken for an empty one and overwritten.
    func read(_ key: String) throws -> Data? {
        let file = file(key)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    func write(_ key: String, _ data: Data) throws {
        try data.write(to: file(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func append(_ key: String, _ data: Data) throws {
        let handle = try FileHandle(forWritingTo: file(key))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    func delete(_ key: String) throws {
        let file = file(key)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}
