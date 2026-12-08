import SwiftUI

/// The picture beside a shell: what it was started to run, by its first word.
public struct ShellProgram: Equatable {
    public var symbol: String
    public var color: Color

    /// The system's grey, which follows dark mode and Increase Contrast.
    private static var systemGray: Color {
        #if os(macOS)
        Color(nsColor: .systemGray)
        #else
        Color(uiColor: .systemGray)
        #endif
    }

    public static func of(title: String) -> ShellProgram {
        let word = title.split(separator: " ").first.map { ($0 as NSString).lastPathComponent.lowercased() } ?? ""
        switch word {
        case "claude", "codex", "gemini", "aider", "opencode", "amp":
            return ShellProgram(symbol: "sparkle", color: Color(red: 0.85, green: 0.47, blue: 0.34))
        case "vim", "nvim", "vi", "nano", "emacs", "hx":
            return ShellProgram(symbol: "pencil.line", color: .green)
        case "git", "lazygit", "gh", "tig":
            return ShellProgram(symbol: "arrow.triangle.branch", color: .orange)
        case "node", "npm", "npx", "yarn", "pnpm", "bun", "deno", "vite":
            return ShellProgram(symbol: "shippingbox.fill", color: Color(red: 0.36, green: 0.62, blue: 0.31))
        case "docker", "kubectl", "k9s", "podman":
            return ShellProgram(symbol: "cube.fill", color: .blue)
        case "ssh", "mosh", "et":
            return ShellProgram(symbol: "network", color: .indigo)
        case "python", "python3", "ipython", "uv", "ruby", "irb", "swift", "cargo", "go", "make", "xcodebuild":
            return ShellProgram(symbol: "chevron.left.forwardslash.chevron.right", color: .teal)
        case "top", "htop", "btop":
            return ShellProgram(symbol: "chart.bar.fill", color: .pink)
        case "tmux", "zellij", "screen":
            return ShellProgram(symbol: "rectangle.split.2x1.fill", color: .purple)
        default:
            return ShellProgram(symbol: "terminal.fill", color: systemGray)
        }
    }
}
