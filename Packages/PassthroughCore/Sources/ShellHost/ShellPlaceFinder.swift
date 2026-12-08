#if os(macOS)
import Foundation
import Darwin
import PassthroughCore

/// Reading where a shell is from its process and the checkout's own files:
/// nothing is run.
extension ShellPlace {
    /// Where the process is, or nil when it can't be asked (it has ended).
    public static func of(processID: Int32) -> ShellPlace? {
        workingDirectory(of: processID).map { at($0) }
    }

    /// The place a folder is. `home` is the user's home folder: a checkout of
    /// the home folder itself (dotfiles) isn't a project every shell belongs to.
    public static func at(_ directory: String, home: String = NSHomeDirectory()) -> ShellPlace {
        let name = directory == home ? "Home" : (directory as NSString).lastPathComponent
        var place = ShellPlace(directory: directory, group: directory, project: name.isEmpty ? "/" : name)
        var folder = URL(fileURLWithPath: directory).standardizedFileURL
        while folder.path != "/", folder.path != home {
            if let found = checkout(at: folder) {
                place.group = found.main.path
                place.project = found.main.lastPathComponent
                place.branch = found.branch
                place.worktree = found.linked ? folder.lastPathComponent : nil
                break
            }
            folder.deleteLastPathComponent()
        }
        return place
    }

    /// The checkout whose top is `folder`: `.git` is a folder in the main one
    /// and, in a linked worktree, a file pointing into the main one's.
    private static func checkout(at folder: URL) -> (main: URL, branch: String?, linked: Bool)? {
        let dotGit = folder.appendingPathComponent(".git")
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isFolder) else { return nil }
        if isFolder.boolValue { return (folder, branch(in: dotGit), false) }
        guard let text = try? String(contentsOf: dotGit, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
        let pointer = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        let gitFolder = URL(fileURLWithPath: pointer, relativeTo: folder).standardizedFileURL
        // …/main/.git/worktrees/name is a worktree of main; anything else (a submodule) stands alone.
        let parts = gitFolder.pathComponents
        if parts.count >= 4, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".git" {
            let main = URL(fileURLWithPath: NSString.path(withComponents: Array(parts.dropLast(3))))
            return (main, branch(in: gitFolder), true)
        }
        return (folder, branch(in: gitFolder), false)
    }

    private static func branch(in gitFolder: URL) -> String? {
        guard let head = try? String(contentsOf: gitFolder.appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        if line.hasPrefix(prefix) { return String(line.dropFirst(prefix.count)) }
        return line.isEmpty ? nil : String(line.prefix(7))
    }

    private static func workingDirectory(of processID: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(processID, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}
#endif
