import SwiftUI

/// Reusable info-icon button that opens a concise popover on tap (including compact iPhones)
/// and shows a hover tooltip via `.help(...)` on pointer/keyboard devices.
struct InfoTip: View {
    let title: String
    let detail: String
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(detail)
        .accessibilityLabel("查看\(title)说明")
        .accessibilityHint("轻点显示说明气泡")
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: "info.circle")
        }
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: 280, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// Applies tooltip, accessibility label, optional hint, Large Content Viewer,
/// and minimum 44x44pt touch target to an icon-only button or menu label.
struct TooltipIconModifier: ViewModifier {
    let label: String
    let systemImage: String?
    let hint: String?
    let minTouchTarget: Bool

    func body(content: Content) -> some View {
        content
            .frame(minWidth: minTouchTarget ? 44 : nil, minHeight: minTouchTarget ? 44 : nil)
            .contentShape(Rectangle())
            .help(label)
            .accessibilityLabel(label)
            .accessibilityHint(hint ?? "")
            .accessibilityShowsLargeContentViewer {
                if let systemImage {
                    Label(label, systemImage: systemImage)
                } else {
                    Text(label)
                }
            }
    }
}

extension View {
    func tooltipIcon(
        _ label: String,
        systemImage: String? = nil,
        hint: String? = nil,
        minTouchTarget: Bool = true
    ) -> some View {
        modifier(
            TooltipIconModifier(
                label: label,
                systemImage: systemImage,
                hint: hint,
                minTouchTarget: minTouchTarget
            )
        )
    }
}

/// Standard icon-only button meeting cross-platform tooltip and 44x44pt touch-target rules.
struct TooltipIconButton: View {
    let title: String
    let systemImage: String
    var role: ButtonRole? = nil
    var hint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityHint(hint ?? "")
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: systemImage)
        }
    }
}
