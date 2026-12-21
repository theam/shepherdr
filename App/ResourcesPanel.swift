import AppKit
import SwiftUI
import ShepherdrCore

/// A session's links stay beside its web page while the user navigates.
struct ResourcesPanel: View {
    let workspace: SessionWorkspace
    let checks: ChecksMonitor
    private static let shown = 10

    var body: some View {
        if workspace.visibleResources.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "bookmark").font(.system(size: 17))
                Text("No resources yet").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                Text("Use the bookmark beside the address to save a link here.")
                    .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 260)
            }
            .multilineTextAlignment(.center).foregroundStyle(Theme.dim).padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let selected = workspace.browser.selected?.resourceKey
            let open = Set(workspace.browser.tabs.compactMap(\.resourceKey))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(SessionResource.Kind.allCases, id: \.self) { kind in
                        let items = SessionResources.ranked(workspace.resources, kind: kind)
                        if !items.isEmpty {
                            let isExpanded = workspace.expandedResourceKinds.contains(kind)
                            Text(kind.title.uppercased()).font(Theme.mono(10, .semibold)).tracking(1)
                                .foregroundStyle(Theme.dim)
                                .padding(.horizontal, 10).padding(.top, 11).padding(.bottom, 4)
                            ForEach(isExpanded ? items : Array(items.prefix(Self.shown))) { resource in
                                row(resource, selected: selected == resource.key, isOpen: open.contains(resource.key))
                            }
                            if items.count > Self.shown {
                                Button {
                                    if isExpanded { workspace.expandedResourceKinds.remove(kind) }
                                    else { workspace.expandedResourceKinds.insert(kind) }
                                } label: {
                                    Text(isExpanded ? "▴ fewer" : "▾ \(items.count - Self.shown) more")
                                        .font(Theme.mono(11)).foregroundStyle(Theme.phosphor)
                                        .padding(.horizontal, 14).padding(.vertical, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    private func row(_ resource: SessionResource, selected: Bool, isOpen: Bool) -> some View {
        let namedLink = resource.kind == .link && resource.title != nil
        return Button { workspace.open(resource) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(Self.glyph(resource.kind)).font(Theme.mono(10.5, .bold))
                    .foregroundStyle(tint(of: resource)).frame(width: 12)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(namedLink ? resource.title ?? resource.name : resource.name)
                            .font(Theme.mono(11, .medium)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(selected ? Theme.phosphor : Theme.text)
                        ChecksMark(state: checks.checks[resource.key]?.state).font(Theme.mono(10, .bold))
                    }
                    if let subtitle = namedLink ? resource.name : resource.title ?? resource.url.host() {
                        Text(subtitle).font(.system(size: 11))
                            .foregroundStyle(Theme.dim).lineLimit(2).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
                if isOpen && !selected {
                    Image(systemName: "rectangle.on.rectangle").font(.system(size: 10)).foregroundStyle(Theme.dim)
                        .accessibilityLabel("Open in a tab")
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(selected ? Theme.phosphor.opacity(0.10) : .clear)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Theme.phosphor).frame(width: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(help(for: resource))
        .contextMenu {
            Button("Open") { workspace.open(resource) }
            Button("Open in Default Browser") {
                NSWorkspace.shared.open(resource.url)
                workspace.countOpen(of: resource.url)
            }
            Button("Copy Link") { copyToPasteboard(resource.url.absoluteString) }
            Divider()
            Button("Remove") { workspace.remove(resource) }
        }
    }

    private func help(for resource: SessionResource) -> String {
        var lines: [String] = []
        if let title = resource.title { lines.append(title) }
        if let status = status(of: resource) { lines.append(status) }
        if let summary = checks.checks[resource.key]?.summary, !summary.isEmpty { lines.append("Checks: " + summary) }
        lines.append(resource.url.absoluteString)
        lines.append("Mentioned \(resource.mentions)× · opened \(resource.opens)×")
        return lines.joined(separator: "\n")
    }

    private static func glyph(_ kind: SessionResource.Kind) -> String {
        switch kind {
        case .pullRequest: "⇄"
        case .issue: "◎"
        case .artifact: "◆"
        case .link: "↗"
        }
    }

    /// Its kind's color while open; lilac once it landed, as GitHub marks merged pull requests and
    /// completed issues; dimmed once dropped.
    private func tint(of resource: SessionResource) -> Color {
        switch checks.outcome(of: resource) {
        case .landed: Theme.lilac
        case .dropped: Theme.dim
        case nil:
            switch resource.kind {
            case .pullRequest: Theme.phosphor
            case .issue: Theme.amber
            case .artifact: Theme.cyan
            case .link: Theme.text
            }
        }
    }

    private func status(of resource: SessionResource) -> String? {
        if let pull = checks.checks[resource.key], !pull.isOpen { return pull.isMerged ? "Merged" : "Closed without merging" }
        return switch checks.issues[resource.key] {
        case .completed: "Closed as completed"
        case .notPlanned: "Closed as not planned"
        case .duplicate: "Closed as a duplicate"
        case .open, nil: nil
        }
    }
}
