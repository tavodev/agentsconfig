import SwiftUI

/// Redesigned master-detail **Activity & History** screen:
/// Left pane has origin filter pills (`All`, `External`, `App Saves`, `Reverts`)
/// + `Dismiss all external` + scannable timeline rows;
/// Right pane shows semantic key-path diffs, direct rollback, and recent snapshots.
struct ActivityHistoryView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var filteredEvents: [ActivityEvent] {
        store.activity.filter { event in
            if let origin = store.activityOriginFilter, event.origin != origin { return false }
            guard !query.isEmpty else { return true }
            return event.path.localizedCaseInsensitiveContains(query)
                || event.agentName.localizedCaseInsensitiveContains(query)
                || event.summary.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectedEvent: ActivityEvent? {
        if let id = store.selectedEventID, let ev = filteredEvents.first(where: { $0.id == id }) {
            return ev
        }
        return filteredEvents.first
    }

    private func count(for origin: FileVersion.Origin) -> Int {
        store.activity.filter { $0.origin == origin }.count
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left: Live Change Feed
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Activity & History"))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(theme.inkPrimary)
                            Text(L("Live file watcher events, app saves, and encrypted rollback snapshots."))
                                .font(.system(size: 12))
                                .foregroundStyle(theme.inkSecondary)
                        }
                        Spacer()
                        if !store.externalChanges.isEmpty {
                            Button {
                                store.dismissAllExternalChanges()
                            } label: {
                                Label(L("Dismiss all external"), systemImage: "checkmark")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    HStack(spacing: 6) {
                        CPFilterPill(title: L("All"), count: store.activity.count, selected: store.activityOriginFilter == nil) {
                            store.activityOriginFilter = nil
                        }
                        CPFilterPill(title: L("External"), count: count(for: .external), selected: store.activityOriginFilter == .external) {
                            store.activityOriginFilter = .external
                        }
                        CPFilterPill(title: L("App Saves"), count: count(for: .app), selected: store.activityOriginFilter == .app) {
                            store.activityOriginFilter = .app
                        }
                        CPFilterPill(title: L("Reverts"), count: count(for: .revert), selected: store.activityOriginFilter == .revert) {
                            store.activityOriginFilter = .revert
                        }
                        Spacer()
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(theme.inkMuted)
                            TextField(L("Filter changes…"), text: $query)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .frame(width: 130)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)

                if filteredEvents.isEmpty {
                    ContentUnavailableView(
                        L("No activity yet"),
                        systemImage: "bolt.horizontal",
                        description: Text(L("Every change an agent — or this app — makes to configs will show up here."))
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredEvents.enumerated()), id: \.element.id) { idx, event in
                                ActivityRow(event: event, selected: selectedEvent?.id == event.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { store.selectedEventID = event.id }
                                    .contextMenu {
                                        Button(L("Open file")) { store.openFile(event.path) }
                                        Button(L("Show in Finder")) { store.revealInFinder(event.path) }
                                    }
                                if idx < filteredEvents.count - 1 {
                                    Divider().overlay(theme.subtleBorder)
                                }
                            }
                        }
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas)

            Divider().overlay(theme.border)

            // Right: Semantic Diff & Rollback Inspector
            ActivityDetailView(overrideEvent: selectedEvent)
                .frame(width: 420)
                .background(theme.card)
        }
        .background(theme.canvas)
        .onAppear {
            if store.selectedEventID == nil { store.selectedEventID = filteredEvents.first?.id }
        }
    }
}

/// Legacy alias kept so any external reference continues to compile.
struct ActivityFeedView: View {
    var body: some View { ActivityHistoryView() }
}

struct ActivityRow: View {
    let event: ActivityEvent
    var selected: Bool = false
    @Environment(\.colorScheme) private var scheme

    private var originMeta: (label: String, tone: SemanticTone) {
        switch event.origin {
        case .external: (L("External"), .accent)
        case .app:      (L("App"), .success)
        case .revert:   (L("Revert"), .purple)
        case .baseline: (L("Baseline"), .neutral)
        }
    }

    var body: some View {
        let theme = CPTheme(scheme: scheme)
        let meta = originMeta
        HStack(alignment: .center, spacing: 10) {
            StatusPill(text: meta.label, tone: meta.tone)
                .frame(width: 72, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(URL(fileURLWithPath: event.path).lastPathComponent)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(1)
                    StatusPill(text: event.agentName, tone: .neutral)
                }
                Text(event.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Text(event.date, style: .relative)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(theme.inkMuted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(selected ? theme.accentContainer.opacity(theme.isDark ? 0.5 : 0.7) : Color.clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(theme.accent).frame(width: 3) }
        }
    }
}

/// Detail pane for the selected activity event with semantic key-path diff and
/// recent snapshot rollback strip.
struct ActivityDetailView: View {
    var overrideEvent: ActivityEvent? = nil
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var event: ActivityEvent? {
        overrideEvent ?? store.activity.first { $0.id == store.selectedEventID }
    }

    var body: some View {
        if let event {
            let versions = store.history(for: event.path)
            VStack(spacing: 0) {
                // Inspector Header
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        let tone: SemanticTone = switch event.origin {
                        case .external: .accent
                        case .app: .success
                        case .revert: .purple
                        case .baseline: .neutral
                        }
                        StatusPill(text: L(event.origin.rawValue.capitalized), tone: tone)
                        Text(event.date, format: .dateTime.hour().minute().day().month())
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(theme.inkMuted)
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(URL(fileURLWithPath: event.path).lastPathComponent) · \(event.agentName)")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(theme.inkPrimary)
                        Text(event.path.replacingOccurrences(of: AppPaths.home, with: "~"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: 8) {
                        if !versions.isEmpty && !store.isReadOnly(event.path) {
                            Button {
                                store.requestRestorePrevious(event.path)
                            } label: {
                                Label(L("Revert to previous"), systemImage: "arrow.uturn.backward")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button {
                            store.openFile(event.path)
                        } label: {
                            Label(L("Open in Editor"), systemImage: "doc.text")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        if store.externalChanges[event.path] != nil {
                            Button(L("Dismiss")) {
                                store.acknowledgeExternal(path: event.path)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(16)

                Divider().overlay(theme.border)

                // Semantic Diff Body
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        CPSectionHeader(
                            title: L("Semantic Key-Path Diff"),
                            trailing: event.changes.isEmpty ? nil : L("%d changes · Secrets redacted", event.changes.count)
                        )

                        if event.changes.isEmpty {
                            CPCard(padding: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(event.summary)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(theme.inkPrimary)
                                    Text(L("In-session diff detail is unavailable for older events. Open History below to compare recorded snapshots."))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(theme.inkSecondary)
                                    Button(L("Open File History")) {
                                        store.openFile(event.path)
                                        store.requestedTab = .history
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(event.changes.enumerated()), id: \.element.id) { idx, c in
                                    ChangeRow(change: c)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                    if idx < event.changes.count - 1 {
                                        Divider().overlay(theme.subtleBorder)
                                    }
                                }
                            }
                            .background(theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                        }

                        // Recent Snapshots Strip
                        if !versions.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                CPSectionHeader(
                                    title: L("Recent Snapshots"),
                                    trailing: L("%d recorded", versions.count)
                                )
                                VStack(spacing: 6) {
                                    ForEach(versions.prefix(4)) { version in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(version.date, format: .dateTime.day().month().hour().minute())
                                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                                    .foregroundStyle(theme.inkPrimary)
                                                Text(L(version.origin.rawValue.capitalized))
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(theme.inkMuted)
                                            }
                                            Spacer()
                                            if !store.isReadOnly(event.path) {
                                                Button(L("Restore")) {
                                                    store.requestRestore(path: event.path, version: version)
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.mini)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(theme.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.subtleBorder, lineWidth: 1))
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        } else {
            ContentUnavailableView(
                L("Select an event"),
                systemImage: "bolt.horizontal.circle",
                description: Text(L("Pick an activity entry to inspect its semantic diff and rollback options."))
            )
        }
    }
}
