import Foundation

/// The sessions of one project (a checkout and its worktrees, or a folder),
/// as a list shows them under one heading.
public struct ShellProjectGroup: Equatable, Identifiable, Sendable {
    /// `ShellPlace.group`, or empty for the sessions whose place isn't known.
    public var id: String
    /// The heading; nil for the sessions whose place isn't known.
    public var project: String?
    public var sessions: [ShellSessionInfo]
}

/// How a list of sessions is laid out: by project, with the ones that have
/// gone quiet for a day apart, where they are easy to clear out.
public enum ShellGrouping {
    /// No output for this long and a session counts as idle.
    public static let idleAfter: Double = 86_400

    /// Everything is most recent output first: the sessions in a project, the
    /// projects by their latest session, and the idle ones. The sessions whose
    /// place isn't known come after the projects. A session someone is being
    /// asked in is never idle.
    public static func layout(_ sessions: [ShellSessionInfo], now: Double) -> (projects: [ShellProjectGroup], idle: [ShellSessionInfo]) {
        var projects: [ShellProjectGroup] = []
        var unplaced: [ShellSessionInfo] = []
        var idle: [ShellSessionInfo] = []
        // Stable, so sessions with the same time keep the host's order.
        let recent = sessions.enumerated().sorted { ($0.element.lastOutputAt, -$0.offset) > ($1.element.lastOutputAt, -$1.offset) }.map(\.element)
        for session in recent {
            if now - session.lastOutputAt >= idleAfter, !(session.running && session.waiting != nil) {
                idle.append(session)
            } else if let place = session.place {
                if let at = projects.firstIndex(where: { $0.id == place.group }) {
                    projects[at].sessions.append(session)
                } else {
                    projects.append(ShellProjectGroup(id: place.group, project: place.project, sessions: [session]))
                }
            } else {
                unplaced.append(session)
            }
        }
        if !unplaced.isEmpty { projects.append(ShellProjectGroup(id: "", project: nil, sessions: unplaced)) }
        return (projects, idle)
    }
}
