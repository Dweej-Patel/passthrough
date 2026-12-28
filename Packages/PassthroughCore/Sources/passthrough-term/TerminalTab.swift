import Darwin
import Foundation

/// The terminal tab this tool runs in, closed once its session was ended from
/// elsewhere (a phone, the app): it has nothing left to show, and Terminal
/// would otherwise keep it open on "[Process completed]".
///
/// Only Apple's Terminal needs telling (others close a tab when its shell
/// exits, or are left to their own setting). It is asked from a process of
/// its own, so macOS asks nobody for permission: Terminal scripting itself.
enum TerminalTab {
    /// Each tab is a window of its own to Terminal's scripting. With only the
    /// tab's tty, says its window's id ("gone" without one). With the id too,
    /// closes that window, and never another that got the tty since; only once
    /// nothing runs in it any more, so Terminal never asks whether to end what does.
    static let script = """
    on run argv
      set target to item 1 of argv
      set wanted to ""
      if (count of argv) > 1 then set wanted to item 2 of argv
      tell application "Terminal"
        repeat with w in windows
          try
            if (count of tabs of w) is 1 and tty of tab 1 of w is target then
              if wanted is "" then return (id of w) as text
              if ((id of w) as text) is wanted then
                if busy of tab 1 of w then return "waiting"
                close w
                return "closed"
              end if
            end if
          end try
        end repeat
      end tell
      return "gone"
    end run
    """

    /// Whether `tty` is a terminal device's path and nothing else: it goes into a command line.
    static func isTerminalDevice(_ tty: String) -> Bool {
        let prefix = "/dev/ttys"
        let rest = tty.dropFirst(prefix.count)
        return tty.hasPrefix(prefix) && !rest.isEmpty && rest.count <= 6 && rest.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter) }
    }

    /// Closes this tool's tab shortly after the tool, and the shell that ran
    /// it, have exited. Returns at once; nothing happens outside Terminal.
    static func closeSoon(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard environment["TERM_PROGRAM"] == "Apple_Terminal",
              let name = ttyname(STDIN_FILENO).map({ String(cString: $0) }), isTerminalDevice(name) else { return }
        // Its window is noted at once, while this tab still has it, then tried for a few
        // seconds: the tab's shell has to finish exiting first. Terminal may close it itself.
        let command = """
        window=$(/usr/bin/osascript -e "$1" "$2" 2>/dev/null)
        case "$window" in ''|*[!0-9]*) exit 0 ;; esac
        for i in 1 2 3 4 5 6 7 8; do
          sleep 0.4
          case "$(/usr/bin/osascript -e "$1" "$2" "$window" 2>/dev/null)" in closed|gone) exit 0 ;; esac
        done
        """
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0)
        }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // A session of its own: not a process of the tab's, and not hung up with it.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        let arguments = ["/bin/sh", "-c", command, "sh", script, name]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        _ = posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, nil)
    }
}
