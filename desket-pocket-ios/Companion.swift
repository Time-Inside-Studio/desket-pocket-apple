import SwiftUI

struct Meters: View {
    @Environment(Pocket.self) private var app
    @AppStorage("meters") private var show = false
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        if show {
            let layout =
                textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 14))
            layout {
                meter("饱腹", "hunger", .orange)
                meter("精力", "energy", .green)
                meter("洁净", "cleanliness", .blue)
            }
        }
    }
    private func meter(_ name: String, _ key: String, _ color: Color) -> some View {
        let value = app.view.number(key)
        return ProgressView(value: value, total: 100) {
            Text(name + " " + String(Int(value))).font(.caption).fixedSize()
        }.tint(
            color)
    }
}

private struct CareButtons: View {
    @Environment(Pocket.self) private var app
    var menu = false
    var body: some View {
        care("喂食", "fork.knife", "feed")
        care("玩耍", "tennisball", "play")
        care(app.view.flag("sleeping") ? "唤醒" : "休息", "moon.stars", "rest")
    }
    private func care(_ label: String, _ icon: String, _ action: String) -> some View {
        Button(label, systemImage: icon) {
            if app.command("role.action", ["action": action]) && menu { app.open(.stage) }
        }.disabled(app.busy)
    }
}

struct CompanionMenu: View {
    @Environment(Pocket.self) private var app
    @AppStorage("meters") private var meters = false
    @State private var stopping = false
    var body: some View {
        List {
            Section("日常互动") {
                CareButtons(menu: true)
                Toggle("显示状态条", isOn: $meters)
            }
            #if os(iOS)
                TimerControls()
            #endif
            if let group = app.current.flatMap({ app.collectionPack(for: $0) }) { ScenePicker(group: group) }
            Section {
                Button("衣柜", systemImage: "tshirt") { app.open(.wardrobe) }
                links([.profile, .preferences, .relations, .sessions, .memory, .events, .book])
            }
            Section {
                links([.settings])
                Button("停止陪伴", role: .destructive) { stopping = true }
            }
        }.disabled(app.busy)
            .confirmationDialog("保存进度并停止陪伴？", isPresented: $stopping) {
                Button("停止陪伴", role: .destructive) { app.stop() }
            }
    }
}

struct MiniCompanion: View {
    @Environment(Pocket.self) private var app
    @AppStorage("miniEnabled") private var enabled = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    @AppStorage("miniLocked") private var locked = false
    @AppStorage("miniX") private var x = 0.96
    @AppStorage("miniY") private var y = 0.74
    @AppStorage("miniZoom") private var zoom = 1.0
    @GestureState private var drag = CGSize.zero
    @GestureState private var scale = 1.0
    @State private var showBubble = false

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height, 132 * min(1.65, max(0.65, zoom * scale)))
            let dx = max(1, geo.size.width - side)
            let dy = max(1, geo.size.height - side - 12)
            if let images = app.textures {
                ZStack {
                    Color.clear
                    Portrait(frame: app.player.frame, textures: images, started: app.player.started)
                        .allowsHitTesting(false)
                }
                .frame(width: side, height: side).contentShape(Rectangle())
                .shadow(color: .black.opacity(0.15), radius: 6, y: 4)
                .overlay(alignment: .top) {
                    if showBubble && !app.bubble.isEmpty {
                        Text(app.bubble).font(.caption).lineLimit(2).padding(8).background(
                            .regularMaterial, in: Capsule()
                        ).offset(y: -26)
                    }
                }
                .onTapGesture(count: 2) { hidden = true }
                .onTapGesture { app.open(.stage, chat: true) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("迷你陪伴，" + app.view.string("name"))
                .accessibilityAction { app.open(.stage, chat: true) }
                .accessibilityAction(named: "隐藏") { hidden = true }
                .gesture(
                    DragGesture(minimumDistance: 8, coordinateSpace: .global).updating($drag) { value, state, _ in
                        if !locked { state = value.translation }
                    }.onEnded { value in
                        if !locked {
                            x = min(1, max(0, x + value.translation.width / dx))
                            y = min(1, max(0, y + value.translation.height / dy))
                        }
                    }
                )
                .simultaneousGesture(
                    MagnifyGesture().updating($scale) { value, state, _ in
                        if !locked { state = value.magnification }
                    }.onEnded { value in if !locked { zoom = min(1.65, max(0.65, zoom * value.magnification)) } }
                )
                .contextMenu {
                    CareButtons()
                    Button("对话", systemImage: "bubble.left") { app.open(.stage, chat: true) }
                    Button("衣柜", systemImage: "tshirt") { app.open(.wardrobe) }.disabled(app.busy)
                    Button(locked ? "解锁" : "锁定", systemImage: locked ? "lock.open" : "lock") { locked.toggle() }
                    Button("复原", systemImage: "arrow.counterclockwise") {
                        x = 0.96
                        y = 0.74
                        zoom = 1
                    }.disabled(locked)
                    Button("停靠到底栏", systemImage: "dock.rectangle") { floating = false }
                    Button("隐藏", systemImage: "eye.slash") { hidden = true }
                    Button("关闭迷你陪伴", role: .destructive) { enabled = false }
                }
                .position(
                    x: side / 2 + min(dx, max(0, dx * x + drag.width)),
                    y: side / 2 + min(dy, max(0, dy * y + drag.height))
                )
                .task(id: app.view.string("replyId")) {
                    showBubble = true
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { showBubble = false }
                }
            }
        }
    }
}

struct CompanionBar: View {
    @Environment(Pocket.self) private var app
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    var body: some View {
        if let pack = app.current, let images = app.textures {
            HStack(spacing: 8) {
                Button {
                    app.open(.stage)
                } label: {
                    HStack(spacing: 10) {
                        Portrait(frame: app.player.frame, textures: images)
                            .frame(width: 36, height: 40).allowsHitTesting(false).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pack.name).font(.subheadline.weight(.semibold))
                            if placement != .inline {
                                Text(app.view.flag("sleeping") ? "休息中" : "正在陪伴").font(.caption).foregroundStyle(
                                    .secondary)
                            }
                        }.lineLimit(1)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.accessibilityHint("打开陪伴画面")
                if placement != .inline {
                    Button {
                        app.open(.stage, chat: true)
                    } label: {
                        Label("打开对话", systemImage: "bubble.left").labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }
                }
                Menu {
                    Button("对话", systemImage: "bubble.left") { app.open(.stage, chat: true) }
                    CareButtons()
                    Button("衣柜", systemImage: "tshirt") { app.open(.wardrobe) }.disabled(app.busy)
                    Button("切换为悬浮角色", systemImage: "rectangle.on.rectangle") { floating = true }
                    Button("隐藏", systemImage: "eye.slash") { hidden = true }
                } label: {
                    Label("更多陪伴操作", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
            }.buttonStyle(.plain).padding(.horizontal, 12).frame(maxWidth: 760)
        }
    }
}
