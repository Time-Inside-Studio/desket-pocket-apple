import SwiftUI

struct Wardrobe: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var comparing = false
    @State private var discard = false
    private var wardrobe: JSON { app.view.object("wardrobe") }
    private var dirty: Bool { wardrobe.object("draft").flag("dirty") }

    var body: some View {
        GeometryReader { geo in
            if let images = app.textures {
                let wide = geo.size.width >= 660 || geo.size.width > geo.size.height
                let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 16))
                layout {
                    VStack(spacing: 10) {
                        Portrait(
                            frame: comparing
                                ? (wardrobe["comparison"] as? JSON ?? app.player.frame) : wardrobe.object("preview"),
                            textures: images
                        )
                        .accessibilityLabel(comparing ? "当前搭配" : "试穿预览")
                        Label(comparing ? "当前搭配" : "按住对比", systemImage: "rectangle.split.2x1")
                            .frame(minHeight: 44).padding(.horizontal).background(.thinMaterial, in: Capsule())
                            .onLongPressGesture(
                                minimumDuration: .infinity, perform: {}, onPressingChanged: { comparing = $0 }
                            )
                            .accessibilityAddTraits(.isButton).accessibilityAction { comparing.toggle() }
                    }
                    .frame(width: wide ? geo.size.width * 0.40 : nil, height: wide ? nil : geo.size.height * 0.43)
                    VStack {
                        Picker(
                            "分类",
                            selection: Binding(
                                get: { wardrobe.string("tab") }, set: { app.command("wardrobe.tab", ["tab": $0]) })
                        ) {
                            Text("衣服").tag("outfit")
                            Text("配件").tag("headwear")
                            Text("姿态").tag("pose")
                            Text("表情").tag("expression")
                        }.pickerStyle(.segmented)
                        choices(images)
                    }
                }.padding(.horizontal)
            }
        }
        .interactiveDismissDisabled(dirty)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { if dirty { discard = true } else { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("应用") { if app.command("wardrobe.confirm") && app.failure == nil { dismiss() } }.disabled(!dirty)
            }
        }
        .confirmationDialog("放弃本次试穿？", isPresented: $discard) { Button("放弃修改", role: .destructive) { dismiss() } }
        .alert("无法应用搭配", isPresented: Binding(get: { app.failure != nil }, set: { if !$0 { app.failure = nil } })) {
            Button("好") { app.failure = nil }
        } message: {
            Text(app.failure ?? "")
        }
    }

    private func choices(_ images: Textures) -> some View {
        let cards = wardrobe.rows("cards")
        return ScrollView {
            if cards.isEmpty { ContentUnavailableView("暂无可选搭配", systemImage: "tshirt") }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94))], spacing: 14) {
                ForEach(cards.indices, id: \.self) { i in
                    let item = cards[i]
                    Button {
                        app.command("wardrobe.select", ["id": item.string("id")])
                    } label: {
                        VStack {
                            Portrait(frame: item.object("thumbnail"), textures: images).allowsHitTesting(false).frame(
                                height: 92)
                            Text(item.string("label")).font(.subheadline)
                        }.padding(8)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(alignment: .topTrailing) {
                                if item.flag("selected") {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).padding(6)
                                }
                            }
                    }.buttonStyle(.plain).disabled(!item.flag("enabled"))
                        .accessibilityAddTraits(item.flag("selected") ? .isSelected : [])
                }
            }
        }.id(wardrobe.string("tab"))
    }
}
