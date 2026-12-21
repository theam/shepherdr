import SwiftUI
import ShepherdrCore

extension SessionPanel {
    var symbol: String {
        switch self {
        case .browser: "globe"
        case .files: "folder"
        case .scenes: "rectangle.stack"
        case .preview: "play.rectangle"
        }
    }
}

/// One set of destinations stays in reach even with the side panel closed.
/// Narrow sessions keep the icons, help and accessible names without captions.
struct SessionPanelRail: View {
    let model: AppModel
    let workspace: SessionWorkspace
    let agent: AgentRow?
    let selected: SessionPanel?
    let compact: Bool
    let select: (SessionPanel) -> Void
    @ViewState private var hovered: SessionPanel?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(model.mediaSessions.panels(for: agent), id: \.self) { item in
                    if item == .scenes {
                        Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 4)
                    }
                    button(item)
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 7)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: compact ? 44 : 64)
        .background(Theme.panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session panels")
    }

    private func button(_ item: SessionPanel) -> some View {
        let active = selected == item
        let opening = workspace.openingStoryboard == item
        let tint = item.isProduction ? Theme.cyan : Theme.phosphor
        let badge = item == .browser ? workspace.browser.tabs.count : 0
        let dirty = hasEdits(item)
        return Button { select(item) } label: {
            VStack(spacing: 4) {
                Group {
                    if opening { ProgressView().controlSize(.small) }
                    else { Image(systemName: item.symbol).font(.system(size: 16, weight: .medium)) }
                }
                .frame(height: 19)
                if !compact {
                    Text(item.rawValue)
                        .font(.system(size: 10, weight: active ? .semibold : .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(active || opening ? tint : hovered == item ? Theme.text : Theme.dim)
            .frame(maxWidth: .infinity).frame(height: compact ? 38 : 50)
            .background(active ? tint.opacity(0.11) : hovered == item ? Theme.line : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .leading) {
                if active { Capsule().fill(tint).frame(width: 2, height: 18) }
            }
            .overlay(alignment: .topTrailing) {
                if dirty {
                    Circle().fill(Theme.amber).frame(width: 6, height: 6).padding(4)
                } else if badge > 0 {
                    Text(badge > 99 ? "99+" : String(badge))
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 3).frame(minWidth: 13, minHeight: 13)
                        .foregroundStyle(active ? tint : Theme.text)
                        .background(Theme.line, in: Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = item }
            else if hovered == item { hovered = nil }
        }
        .accessibilityLabel(item.rawValue)
        .accessibilityValue(opening ? "Opening" : dirty ? "Unsaved edits" : badge > 0 ? String(badge) : "")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help((active ? "Hide " : "") + help(item) + (dirty ? " · Unsaved edits" : ""))
    }

    private func hasEdits(_ item: SessionPanel) -> Bool {
        switch item {
        case .files: workspace.files.tabs.contains { $0.document?.isDirty == true }
        case .scenes: agent.map(model.mediaSessions.hasEdits) == true
        default: false
        }
    }

    private func help(_ item: SessionPanel) -> String {
        switch item {
        case .browser: "Browser (⌘B) · Tabs and session resources" + (model.browserProfiles.hasChoice ? " · \(workspace.browser.profile.name)" : "")
        case .files: "Files (⌥⌘F) · Browse and edit the session folder"
        case .scenes: "Scenes · Inspect scenes and compare takes"
        case .preview: "Preview · Play the assembled video or presentation"
        }
    }
}
