import Foundation
import PassthroughCore

/// Where files a phone pastes into a session (`upload`) are saved: one
/// folder of the Mac user's own, holding the newest `keep`, and no more than
/// `keepBytes` in all (the newest file always stays). A pasted path is read
/// by whatever runs in the session (Claude Code attaches the image), so a
/// file stays a while after its paste.
public final class PasteFolder: @unchecked Sendable {
    public let directory: URL
    public let keep: Int
    public let keepBytes: Int
    private let lock = NSLock()
    /// Names of files still being written (`create` until `finished`): pruning leaves them alone.
    private var writing: Set<String> = []

    /// The one for the default folder, shared by every listener (USB and Wi-Fi,
    /// iroh), so each prune knows the files the others are writing.
    public static let shared = PasteFolder()

    public init(directory: URL = PasteFolder.defaultDirectory(), keep: Int = 30, keepBytes: Int = 256 << 20) {
        self.directory = directory
        self.keep = max(1, keep)
        self.keepBytes = max(0, keepBytes)
    }

    /// `~/Library/Caches/<identifier>/Pasted`: no spaces, so a pasted path needs no quoting.
    public static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(PassthroughProtocol.identifier, isDirectory: true)
            .appendingPathComponent("Pasted", isDirectory: true)
    }

    /// A new empty file named for now (`pasted-20261125-091500-a1b2.png`), and its handle.
    func create(extension ext: String) throws -> (url: URL, handle: FileHandle) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = Self.stamp.string(from: Date())
        for _ in 0..<8 {
            let suffix = String(UInt16.random(in: 0...UInt16.max), radix: 16)
            let url = directory.appendingPathComponent("pasted-\(stamp)-\(suffix).\(ext)")
            // `createFile` would replace a file already there.
            guard !fm.fileExists(atPath: url.path),
                  fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { continue }
            let handle = try FileHandle(forWritingTo: url)
            writing.insert(url.lastPathComponent)
            return (url, handle)
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// A file from `create` is written (or removed): pruning may take it from now on.
    func finished(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        writing.remove(url.lastPathComponent)
    }

    /// Drops all but the newest `keep` files, and older ones past `keepBytes` in
    /// all; never one still being written, nor `sparing` (the file just saved,
    /// whose path is about to be answered, however long ago it was started).
    func prune(sparing: URL? = nil) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.creationDateKey, .fileSizeKey]
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                     options: [.skipsHiddenFiles]) else { return }
        let newestFirst = files.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url: url, date: values?.creationDate ?? .distantPast, size: values?.fileSize ?? 0)
        }.sorted { $0.date > $1.date }
        var total = 0
        for (index, file) in newestFirst.enumerated() {
            total += file.size
            guard !writing.contains(file.url.lastPathComponent), file.url.lastPathComponent != sparing?.lastPathComponent else { continue }
            if index >= keep || (index > 0 && total > keepBytes) { try? fm.removeItem(at: file.url) }
        }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
}
