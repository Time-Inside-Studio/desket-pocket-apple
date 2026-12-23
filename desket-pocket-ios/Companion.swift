import SwiftUI

#if os(iOS)
    import UIKit
#endif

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
            HStack(spacing: 4) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                Text(String(Int(value))).font(.caption.weight(.semibold)).monospacedDigit()
            }.fixedSize()
        }.tint(color)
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
            #if os(iOS)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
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
            Section("角色与记录") {
                Button("衣柜", systemImage: "tshirt") { app.open(.wardrobe) }
                links([.profile, .preferences, .relations, .sessions, .memory, .events, .book])
            }
            Section {
                links([.care, .sync, .settings])
                Button("停止陪伴", systemImage: "stop.circle", role: .destructive) { stopping = true }
            }
        }.grouped().disabled(app.busy)
            .confirmationDialog("保存进度并停止陪伴？", isPresented: $stopping) {
                Button("停止陪伴", role: .destructive) { app.stop() }
            }
    }
}

enum MiniPeekEdge: String {
    case none, left, right
    var angle: Double {
        switch self {
        case .none: 0
        case .left: 90
        case .right: -90
        }
    }
}

struct MiniCompanion: View {
    @Environment(Pocket.self) private var app
    @Environment(\.colorScheme) private var scheme
    @AppStorage("miniEnabled") private var enabled = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    @AppStorage("miniLocked") private var locked = false
    @AppStorage("miniX") private var x = 0.96
    @AppStorage("miniY") private var y = 0.74
    @AppStorage("miniZoom") private var zoom = 1.0
    @AppStorage("miniEdge") private var edgeRaw = MiniPeekEdge.none.rawValue
    @AppStorage("useCollectionPalette") private var usePalette = true
    @GestureState private var drag = CGSize.zero
    @GestureState private var scale = 1.0
    @State private var showBubble = false

    private var edge: MiniPeekEdge { MiniPeekEdge(rawValue: edgeRaw) ?? .none }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height, 132 * min(1.65, max(0.65, zoom * scale)))
            let dx = max(1, geo.size.width - side)
            let dy = max(1, geo.size.height - side - 12)
            let isPeeking = edge != .none
            let posX: CGFloat = {
                switch edge {
                case .left:
                    return side * 0.25 - side * 0.5 + max(0, drag.width)
                case .right:
                    return geo.size.width - side * 0.25 + side * 0.5 + min(0, drag.width)
                case .none:
                    return side / 2 + min(dx, max(0, dx * x + drag.width))
                }
            }()
            let posY = side / 2 + min(dy, max(0, dy * y + drag.height))
            let palette = usePalette ? app.activePalette : nil

            if let images = app.textures {
                ZStack {
                    Color.clear
                    Portrait(
                        frame: app.player.frame,
                        textures: images,
                        started: app.player.started,
                        tracks: app.player.tracks,
                        rotationAngle: edge.angle,
                        active: !app.showingWardrobe && app.tab != .stage,
                        idleFPSCap: 8
                    )
                    .allowsHitTesting(false)
                }
                .frame(width: side, height: side)
                .contentShape(Rectangle())
                .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                .overlay(alignment: .top) {
                    if showBubble && !app.bubble.isEmpty && !isPeeking {
                        Text("\(app.view.string("name"))：\(app.bubble)")
                            .font(.caption)
                            .lineLimit(2)
                            .foregroundStyle(palette?.assistantBubbleText(dark: scheme == .dark) ?? .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background {
                                if let fill = palette?.assistantBubbleFill(dark: scheme == .dark) {
                                    Capsule().fill(fill).shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                                } else {
                                    Capsule().fill(.regularMaterial)
                                }
                            }
                            .frame(maxWidth: 210)
                            .offset(y: -30)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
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
                        guard !locked else { return }
                        let tx = value.translation.width
                        let ty = value.translation.height
                        withAnimation(.snappy(duration: 0.22)) {
                            if edge == .left {
                                if tx >= 12 {
                                    edgeRaw = MiniPeekEdge.none.rawValue
                                    x = 0.02
                                    hapticTick()
                                }
                                y = min(1, max(0, y + ty / dy))
                                return
                            }
                            if edge == .right {
                                if tx <= -12 {
                                    edgeRaw = MiniPeekEdge.none.rawValue
                                    x = 0.98
                                    hapticTick()
                                }
                                y = min(1, max(0, y + ty / dy))
                                return
                            }

                            let rawX = dx * x + tx
                            let rawY = dy * y + ty

                            // Edge-peek trigger: push >= 48pt beyond left/right edge
                            if rawX <= -48 {
                                edgeRaw = MiniPeekEdge.left.rawValue
                                x = 0
                                hapticTick()
                            } else if rawX >= dx + 48 {
                                edgeRaw = MiniPeekEdge.right.rawValue
                                x = 1
                                hapticTick()
                            } else {
                                x = min(1, max(0, rawX / dx))
                            }

                            // Bottom-sit trigger: push >= 18pt past bottom edge; pull >= 28pt up to stand
                            let isSitting = app.view.string("edgePose") == "sitting"
                            if edgeRaw == MiniPeekEdge.none.rawValue && !app.view.flag("sleeping") {
                                if rawY >= dy + 18 && !isSitting {
                                    app.command("overlay.edge", ["pose": "sitting"])
                                    hapticTick()
                                } else if isSitting && ty <= -28 {
                                    app.command("overlay.edge", ["pose": "standing"])
                                    hapticTick()
                                }
                            }
                            y = min(1, max(0, rawY / dy))
                        }
                    }
                )
                .simultaneousGesture(
                    MagnifyGesture().updating($scale) { value, state, _ in
                        if !locked { state = value.magnification }
                    }.onEnded { value in
                        if !locked { zoom = min(1.65, max(0.65, zoom * value.magnification)) }
                    }
                )
                .contextMenu {
                    CareButtons()
                    Button("对话", systemImage: "bubble.left") { app.open(.stage, chat: true) }
                    Button("衣柜", systemImage: "tshirt") { app.open(.wardrobe) }.disabled(app.busy)
                    Button(locked ? "解锁" : "锁定", systemImage: locked ? "lock.open" : "lock") { locked.toggle() }
                    Button("复原", systemImage: "arrow.counterclockwise") {
                        withAnimation(.snappy) {
                            x = 0.96
                            y = 0.74
                            zoom = 1
                            edgeRaw = MiniPeekEdge.none.rawValue
                        }
                        if !app.view.string("edgePose").isEmpty {
                            app.command("overlay.edge", ["pose": "standing"])
                        }
                    }.disabled(locked)
                    Button("停靠到底栏", systemImage: "dock.rectangle") { floating = false }
                    Button("隐藏", systemImage: "eye.slash") { hidden = true }
                    Button("关闭迷你陪伴", role: .destructive) { enabled = false }
                }
                .position(x: posX, y: posY)
                .animation(.snappy(duration: 0.22), value: edgeRaw)
                .task(id: app.view.string("replyId")) {
                    withAnimation(.snappy) { showBubble = true }
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled {
                        withAnimation(.easeOut) { showBubble = false }
                    }
                }
            }
        }
    }

    private func hapticTick() {
        #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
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
                        Label("打开对话", systemImage: "bubble.left").labelStyle(.iconOnly)
                    }
                    .tooltipIcon("打开对话", systemImage: "bubble.left")
                }
                Menu {
                    Button("对话", systemImage: "bubble.left") { app.open(.stage, chat: true) }
                    CareButtons()
                    Button("衣柜", systemImage: "tshirt") { app.open(.wardrobe) }.disabled(app.busy)
                    Button("切换为悬浮角色", systemImage: "rectangle.on.rectangle") { floating = true }
                    Button("隐藏", systemImage: "eye.slash") { hidden = true }
                } label: {
                    Label("更多陪伴操作", systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .tooltipIcon("更多陪伴操作", systemImage: "ellipsis")
            }.buttonStyle(.plain).padding(.horizontal, 12).frame(maxWidth: 760)
        }
    }
}
