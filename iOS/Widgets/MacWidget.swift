import AppIntents
import SwiftUI
import WidgetKit
import PassthroughCore
import PassthroughUI

/// The Mac at a glance, as the app last saw it: awake time counting down,
/// battery, and shells waiting on a question; once the Mac stops answering,
/// or after `MacSnapshot.staleAfter`, when it was last heard. Tapping it opens the Mac tab.
/// Medium and large list its running shells too, each opening that shell. Its setting
/// picks the Mac; left as it is, it follows the Mac selected in the app.
struct MacWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: MacSnapshot.widgetKind, intent: MacWidgetIntent.self, provider: Provider()) { entry in
            MacWidgetView(snapshot: entry.snapshot, stale: entry.stale)
                .containerBackground(for: .widget) { PTColor.surface }
                .widgetURL(AppLink.mac(entry.snapshot?.macID).url)
        }
        .configurationDisplayName("Mac")
        // A constant, one per edition: built from AppEdition.appName, the widget
        // extension crashed in WidgetKit while the widget gallery read it.
        #if PT_REMOTE
        .description("Your Mac's awake time and shells, as Passthrough Remote last saw them.")
        #else
        .description("Your Mac's awake time and shells, as Passthrough last saw them.")
        #endif
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }

    struct Entry: TimelineEntry {
        let date: Date
        let snapshot: MacSnapshot?

        /// Out of reach, or too long without word: say when it was last heard.
        var stale: Bool {
            guard let snapshot else { return false }
            return !snapshot.reachable || date >= snapshot.updatedAt + MacSnapshot.staleAfter
        }
    }

    struct Provider: AppIntentTimelineProvider {
        func placeholder(in context: Context) -> Entry {
            Entry(date: .now, snapshot: MacSnapshot(
                macName: "MacBook Pro", reachable: true, awake: true, awakeUntil: .now + 11_400,
                battery: 0.64, charging: false, vpnOn: false, runningShells: 3, waiting: 1, updatedAt: .now,
                shells: [.init(id: "1", name: "claude", asking: true, place: "website · main"),
                         .init(id: "2", name: "npm run dev", asking: false, place: "website · main"),
                         .init(id: "3", name: "zsh", asking: false, place: nil)]))
        }

        func snapshot(for configuration: MacWidgetIntent, in context: Context) async -> Entry {
            context.isPreview ? placeholder(in: context) : Entry(date: .now, snapshot: Self.load(configuration))
        }

        func timeline(for configuration: MacWidgetIntent, in context: Context) async -> Timeline<Entry> {
            // The app reloads this whenever it learns something; the countdown
            // runs by itself meanwhile, until the snapshot goes stale.
            let snapshot = Self.load(configuration)
            var entries = [Entry(date: .now, snapshot: snapshot)]
            if let snapshot, snapshot.updatedAt + MacSnapshot.staleAfter > .now {
                entries.append(Entry(date: snapshot.updatedAt + MacSnapshot.staleAfter, snapshot: snapshot))
            }
            return Timeline(entries: entries, policy: .never)
        }

        /// The chosen Mac as last seen, or the one the app shows now.
        private static func load(_ configuration: MacWidgetIntent) -> MacSnapshot? {
            guard let id = configuration.chosenMacID else { return MacSnapshot.load() }
            return MacSnapshot.load(macID: id)
        }
    }
}

private struct MacWidgetView: View {
    let snapshot: MacSnapshot?
    let stale: Bool
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let snapshot {
            switch family {
            case .systemMedium:
                HStack(alignment: .top, spacing: 14) {
                    status(snapshot).frame(width: 118)
                    ShellList(snapshot: snapshot, stale: stale, limit: 3)
                }
            case .systemLarge:
                VStack(alignment: .leading, spacing: 10) {
                    status(snapshot).frame(height: 100)
                    Divider()
                    ShellList(snapshot: snapshot, stale: stale, limit: MacSnapshot.maxShells)
                }
            default:
                status(snapshot)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "laptopcomputer").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("Open \(AppEdition.appName) to see your Mac here.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func status(_ snapshot: MacSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: snapshot.awake ? "cup.and.saucer.fill" : "laptopcomputer")
                    .foregroundStyle(snapshot.awake ? PTColor.tintText : .secondary)
                if snapshot.waiting > 0 {
                    Spacer(minLength: 0)
                    Circle().fill(PTColor.attention).frame(width: 9, height: 9).accessibilityLabel("A shell needs you")
                }
            }
            Spacer(minLength: 0)
            Group {
                if stale {
                    Text("Last heard \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                } else if snapshot.awake, !snapshot.charging, let until = snapshot.awakeUntil, until > .now {
                    Text(timerInterval: snapshot.updatedAt...until, countsDown: true, showsHours: true).monospacedDigit()
                } else {
                    Text(snapshot.awake ? (snapshot.charging ? "Plugged in" : "Awake") : "Sleeps as usual")
                }
            }
            .font(.title3.weight(.bold))
            .minimumScaleFactor(0.7)
            .lineLimit(1)
            Text(detail(snapshot)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Text(snapshot.macName).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func detail(_ s: MacSnapshot) -> String {
        if s.waiting > 0 { return s.waiting == 1 ? "A shell needs you" : "\(s.waiting) shells need you" }
        var parts: [String] = []
        if let battery = s.battery { parts.append(MacFormat.percent(battery)) }
        parts.append(s.runningShells == 1 ? "1 shell" : "\(s.runningShells) shells")
        if stale { return parts.joined(separator: " · ") + (s.reachable ? "" : " · not answering") }
        return parts.joined(separator: " · ") + " · \(s.updatedAt.formatted(date: .omitted, time: .shortened))"
    }
}

/// The Mac's running shells, those needing you first; each opens that shell, on that Mac.
/// Their names are hidden while the phone is locked (StandBy, the Lock Screen).
private struct ShellList: View {
    let snapshot: MacSnapshot
    let stale: Bool
    let limit: Int

    var body: some View {
        let shells = Array((snapshot.shells ?? []).prefix(limit))
        VStack(alignment: .leading, spacing: 7) {
            if shells.isEmpty {
                Text(snapshot.shells == nil ? "Open \(AppEdition.appName) to list its shells here." : "No shells running")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(shells) { shell in
                    Link(destination: AppLink.session(shell.id, mac: snapshot.macID).url) { row(shell) }
                }
                let more = snapshot.runningShells - shells.count
                if more > 0 {
                    Text("\(more) more").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .opacity(stale ? 0.6 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ shell: MacSnapshot.Shell) -> some View {
        HStack(spacing: 8) {
            Image(systemName: shell.asking ? "exclamationmark.bubble.fill" : "terminal")
                .font(.caption)
                .foregroundStyle(shell.asking ? PTColor.attention : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(shell.name).font(.caption.weight(.semibold)).lineLimit(1)
                if shell.asking {
                    Text("Needs you").font(.caption2).foregroundStyle(PTColor.attentionText).lineLimit(1)
                } else if let place = shell.place {
                    Text(place).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .privacySensitive()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
