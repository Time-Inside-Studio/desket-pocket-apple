import SwiftUI

#if os(iOS)
    import UIKit
#endif

struct Wardrobe: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.themeAccentForeground) private var themeAccentForeground
    @State private var comparing = false
    @State private var discard = false
    private var wardrobe: JSON { app.view.object("wardrobe") }
    private var dirty: Bool { wardrobe.object("draft").flag("dirty") }

    var body: some View {
        GeometryReader { geo in
            if let images = app.textures {
                let wide = geo.size.width >= 660 || geo.size.width > geo.size.height
                let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 14))
                layout {
                    previewStage(images)
                        .frame(width: wide ? geo.size.width * 0.42 : nil, height: wide ? nil : geo.size.height * 0.43)
                    VStack(spacing: 10) {
                        Picker(
                            "分类",
                            selection: Binding(
                                get: { wardrobe.string("tab") },
                                set: { app.command("wardrobe.tab", ["tab": $0]) })
                        ) {
                            Text("衣服").tag("outfit")
                            Text("配件").tag("headwear")
                            Text("姿态").tag("pose")
                            Text("表情").tag("expression")
                        }
                        .pickerStyle(.segmented)
                        choices(images)
                    }
                }
                .padding(.horizontal)
            }
        }
        .interactiveDismissDisabled(dirty)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { if dirty { discard = true } else { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("应用") {
                    #if os(iOS)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    if app.command("wardrobe.confirm") && app.failure == nil { dismiss() }
                }
                .disabled(!dirty)
            }
        }
        .confirmationDialog("放弃本次试穿？", isPresented: $discard) {
            Button("放弃修改", role: .destructive) { dismiss() }
        }
        .alert("无法应用搭配", isPresented: Binding(get: { app.failure != nil }, set: { if !$0 { app.failure = nil } })) {
            Button("好") { app.failure = nil }
        } message: {
            Text(app.failure ?? "")
        }
    }

    private func previewStage(_ images: Textures) -> some View {
        let poses = wardrobe.rows("poses").filter { $0.flag("enabled") }
        let currentPose = wardrobe.string("previewPose")
        return VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 20)
                    .fill(
                        RadialGradient(
                            colors: [themeAccent.opacity(0.12), .clear],
                            center: .center, startRadius: 10, endRadius: 180))
                Portrait(
                    frame: comparing
                        ? (wardrobe["comparison"] as? JSON ?? app.player.frame) : wardrobe.object("preview"),
                    textures: images
                )
                .padding(8)
                .accessibilityLabel(comparing ? "当前搭配" : "试穿预览")

                Text(comparing ? "当前搭配" : (dirty ? "试穿中" : "预览"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(comparing ? themeAccentForeground : (dirty ? themeAccent : .secondary))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        comparing ? AnyShapeStyle(themeAccent) : AnyShapeStyle(.regularMaterial),
                        in: Capsule())
                    .padding(10)
                    .animation(.snappy, value: comparing)
            }

            HStack(spacing: 8) {
                Label(comparing ? "松开回到试穿" : "按住对比", systemImage: "rectangle.split.2x1")
                    .font(.caption.weight(.medium))
                    .frame(minHeight: 38)
                    .padding(.horizontal, 14)
                    .background(.thinMaterial, in: Capsule())
                    .onLongPressGesture(
                        minimumDuration: .infinity, perform: {},
                        onPressingChanged: { pressed in
                            if pressed != comparing {
                                #if os(iOS)
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                #endif
                                comparing = pressed
                            }
                        }
                    )
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { comparing.toggle() }

                if poses.count > 1 && wardrobe.string("tab") != "pose" {
                    Menu {
                        ForEach(poses.indices, id: \.self) { idx in
                            let p = poses[idx]
                            Button {
                                app.command("wardrobe.pose", ["pose": p.string("id")])
                            } label: {
                                if p.string("id") == currentPose {
                                    Label(p.string("label"), systemImage: "checkmark")
                                } else {
                                    Text(p.string("label"))
                                }
                            }
                        }
                    } label: {
                        Label("姿态", systemImage: "figure.stand")
                            .font(.caption.weight(.medium))
                            .frame(minHeight: 38)
                            .padding(.horizontal, 12)
                            .background(.thinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func choices(_ images: Textures) -> some View {
        let cards = wardrobe.rows("cards")
        var sectionOrder: [String] = []
        var grouped: [String: [JSON]] = [:]
        for card in cards {
            let sec = card.string("section").isEmpty ? "可选项" : card.string("section")
            if grouped[sec] == nil { sectionOrder.append(sec) }
            grouped[sec, default: []].append(card)
        }

        return ScrollView {
            if cards.isEmpty {
                ContentUnavailableView("暂无可选搭配", systemImage: "tshirt")
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(sectionOrder, id: \.self) { sectionTitle in
                        let items = grouped[sectionTitle] ?? []
                        if sectionOrder.count > 1 {
                            Text(sectionTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 12)], spacing: 12) {
                            ForEach(items.indices, id: \.self) { i in
                                let item = items[i]
                                let selected = item.flag("selected")
                                Button {
                                    #if os(iOS)
                                        UISelectionFeedbackGenerator().selectionChanged()
                                    #endif
                                    app.command("wardrobe.select", ["id": item.string("id")])
                                } label: {
                                    VStack(spacing: 6) {
                                        Portrait(frame: item.object("thumbnail"), textures: images)
                                            .allowsHitTesting(false)
                                            .frame(height: 88)
                                        Text(item.string("label"))
                                            .font(.caption.weight(selected ? .semibold : .regular))
                                            .lineLimit(2)
                                            .multilineTextAlignment(.center)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(8)
                                    .background(
                                        selected ? themeAccent.opacity(0.14) : Color.secondary.opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 16))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16)
                                            .strokeBorder(selected ? themeAccent : .clear, lineWidth: 2))
                                    .overlay(alignment: .topTrailing) {
                                        if selected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(themeAccent)
                                                .padding(6)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(!item.flag("enabled"))
                                .opacity(item.flag("enabled") ? 1 : 0.45)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .id(wardrobe.string("tab"))
    }
}
