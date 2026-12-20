import SwiftUI

struct Stage: View {
    @Environment(Pocket.self) private var app
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("opacity") private var opacity = 0.72
    @AppStorage("meters") private var meters = false
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var width: CGFloat = 0
    @State private var detent = PresentationDetent.medium
    @State private var showSessions = false

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            HStack(spacing: 0) {
                canvas(clearance: !wide && app.showingConversation ? geo.size.height * 0.56 : 0)
                if wide && app.showingConversation {
                    Divider()
                    Conversation(close: close)
                        .frame(width: min(490, geo.size.width * 0.47))
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
            .sheet(
                isPresented: Binding(
                    get: { app.showingConversation && width > 0 && width < 700 && app.page == .stage },
                    set: { if !$0 && width > 0 && width < 700 { close() } })
            ) {
                NavigationStack {
                    Conversation(close: close, sessions: { showSessions = true })
                        .compactTitle()
                        .navigationDestination(isPresented: $showSessions) {
                            Records(page: .sessions, onSelect: { showSessions = false }).navigationTitle("会话管理")
                        }
                }
                .presentationDetents([.medium, .large], selection: $detent)
                .presentationDragIndicator(.visible)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationBackground(.background.opacity(opaque || showSessions ? 1 : opacity))
                .alert(
                    "Desket Pocket",
                    isPresented: Binding(get: { app.failure != nil }, set: { if !$0 { app.failure = nil } })
                ) {
                    Button("好") { app.failure = nil }
                } message: {
                    Text(app.failure ?? "")
                }
                .onChange(of: showSessions) { if showSessions { detent = .large } }
            }
        }
    }

    private func close() {
        app.showingConversation = false
        showSessions = false
        detent = .medium
    }

    private var visibleMeters: Bool { meters && !(textSize.isAccessibilitySize && app.showingConversation) }
    private func canvas(clearance: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [.indigo.opacity(0.12), .clear, .teal.opacity(0.09)], startPoint: .topLeading,
                endPoint: .bottomTrailing)
            if let group = app.current.flatMap({ app.collectionPack(for: $0) }) { SceneBackground(group: group) }
            if let images = app.textures {
                Portrait(frame: app.player.frame, textures: images, started: app.player.started, touch: app.touch)
                    .padding(.horizontal, 8).padding(.top, visibleMeters ? 52 : 8).padding(.bottom, clearance)
                    .animation(reduced ? nil : .snappy, value: clearance)
                    .accessibilityElement(children: .ignore).accessibilityLabel(app.view.string("name"))
                    .accessibilityAction(named: "对话") { app.showingConversation = true }
                    .accessibilityAction(named: "喂食") { app.command("role.action", ["action": "feed"]) }
                    .accessibilityAction(named: "玩耍") { app.command("role.action", ["action": "play"]) }
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 12) {
                if visibleMeters {
                    Meters().padding(.horizontal, 12).padding(.vertical, 6).background(
                        .regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
                if !app.bubble.isEmpty && !app.showingConversation {
                    ViewThatFits(in: .vertical) {
                        Text(app.bubble).fixedSize(horizontal: false, vertical: true)
                        ScrollView { Text(app.bubble).textSelection(.enabled) }
                    }.padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                        .frame(maxHeight: 150, alignment: .top)
                }
            }.padding(.horizontal).padding(.top, 8).frame(maxWidth: 540)
        }
        .safeAreaInset(edge: .bottom) {
            if clearance == 0 && !app.showingConversation {
                Composer { app.open(.sessions) }
                    .frame(maxWidth: 620).padding(.horizontal, 12).padding(.bottom, 6)
            }
        }
    }
}

private struct Composer: View {
    @Environment(Pocket.self) private var app
    @State private var addingAction = false
    @State private var assist: Assistance?
    @FocusState private var focused: Bool
    let sessions: () -> Void
    var body: some View {
        @Bindable var app = app
        VStack(spacing: 4) {
            if addingAction || !app.action.isEmpty {
                HStack {
                    TextField("实际行动", text: $app.action, axis: .vertical).lineLimit(1...3)
                    Button("移除行动", systemImage: "xmark.circle.fill") {
                        app.action = ""
                        addingAction = false
                    }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
                }.padding(.leading).disabled(app.busy).background(
                    .regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
            HStack(alignment: .bottom, spacing: 6) {
                Menu {
                    Button("添加实际行动", systemImage: "figure.walk") { addingAction = true }
                    AssistanceMenu(selection: $assist)
                    Button("会话管理", systemImage: "bubble.left.and.text.bubble.right", action: sessions)
                } label: {
                    Label("对话选项", systemImage: "plus").labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                .disabled(app.busy).glassEffect(.regular.interactive(), in: .circle)
                .modifier(AssistanceDialogs(selection: $assist))
                HStack(alignment: .bottom, spacing: 2) {
                    TextField("说点什么…", text: $app.draft, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...4).focused($focused).disabled(app.busy)
                        .padding(.vertical, 11).padding(.leading, 16)
                    Button {
                        app.send()
                    } label: {
                        if app.busy {
                            ProgressView().frame(width: 44, height: 44)
                        } else {
                            Label("发送", systemImage: "arrow.up.circle.fill").labelStyle(.iconOnly).font(.title).frame(
                                width: 44, height: 44)
                        }
                    }.disabled(
                        app.busy || (app.draft + app.action).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.glassEffect(.regular, in: .rect(cornerRadius: 23))
                if app.page == .stage && !app.showingConversation {
                    Button {
                        focused = false
                        app.showingConversation = true
                    } label: {
                        Label("展开对话", systemImage: "bubble.left.and.bubble.right").labelStyle(.iconOnly).frame(
                            width: 44, height: 44)
                    }.glassEffect(.regular.interactive(), in: .circle)
                }
            }
        }
    }
}

struct Conversation: View {
    @Environment(Pocket.self) private var app
    var close: (() -> Void)?
    var sessions: (() -> Void)?
    private func manage() {
        if let sessions { sessions() } else { app.open(.sessions) }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: manage) {
                    Label(app.view.object("session").string("title"), systemImage: "bubble.left.and.text.bubble.right")
                        .lineLimit(1).font(.headline).frame(minHeight: 44)
                }.disabled(app.busy).accessibilityHint("管理会话")
                Spacer()
                if !app.service.enabled { Text("本地对话").font(.caption).foregroundStyle(.secondary) }
                if let close {
                    Button(action: close) {
                        Label("收起对话", systemImage: "xmark.circle.fill").labelStyle(.iconOnly).font(.title2).frame(
                            width: 44, height: 44)
                    }
                    .foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).padding(.top, sessions == nil ? 0 : 10)
            transcript.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Composer(sessions: manage).padding(.horizontal, 12).padding(.bottom, 6).frame(maxWidth: 680)
        }
        .frame(maxWidth: 800)
    }
    private var transcript: some View {
        let offset = Int(app.view.number("historyOffset"))
        let rows = app.view.rows(offset > 0 ? "historyPage" : "messages")
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if offset + rows.count < Int(app.view.number("historyTotal")) {
                        Button("更早的消息") { app.command("session.history", ["offset": offset + rows.count]) }
                    }
                    ForEach(rows.indices, id: \.self) { i in
                        let row = rows[i]
                        message(row.string("text"), user: row.string("role") == "user")
                            .contextMenu {
                                if row.string("role") == "user" && !app.service.memory.isEmpty {
                                    Button("整理为记忆") {
                                        app.command(
                                            "memory.remember",
                                            [
                                                "sourceId": row.string("id"),
                                                "sessionId": app.view.object("session").string("id"),
                                            ])
                                    }
                                }
                            }
                    }
                    if offset > 0 { Button("回到最新") { app.command("session.history", ["offset": 0]) } }
                    if !app.sending.isEmpty { message(app.sending, user: true) }
                    if !app.streaming.isEmpty { message(app.streaming, user: false) }
                    if rows.isEmpty && app.sending.isEmpty {
                        Text("和" + app.view.string("name") + "打个招呼吧").foregroundStyle(.secondary).padding(.vertical, 30)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(.horizontal)
            }.scrollDismissesKeyboard(.interactively)
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: app.view.rows("messages").last?.string("id")) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: app.streaming) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: offset) { if offset == 0 { proxy.scrollTo("end", anchor: .bottom) } }
        }
    }
    private func message(_ text: String, user: Bool) -> some View {
        Text(text).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 10)
            .foregroundStyle(user ? Color.white : .primary)
            .background(user ? Color.indigo : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 19))
            .accessibilityLabel((user ? "我，" : app.view.string("name") + "，") + text)
            .padding(user ? .leading : .trailing, 44).frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }
}
