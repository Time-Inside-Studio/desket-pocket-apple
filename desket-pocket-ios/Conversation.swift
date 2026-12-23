import SwiftUI

#if os(iOS)
    import UIKit
#endif

private enum ChatDrawerSize: Int, CaseIterable {
    case compact = 0
    case half = 1
    case full = 2

    var fraction: CGFloat {
        switch self {
        case .compact: 0.0
        case .half: 0.50
        case .full: 1.0
        }
    }

    var nextLabel: String {
        switch self {
        case .compact: "展开对话"
        case .half: "全屏"
        case .full: "收起"
        }
    }

    var next: Self {
        Self.allCases[(rawValue + 1) % Self.allCases.count]
    }
}

struct Stage: View {
    @Environment(Pocket.self) private var app
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.themeAccent) private var themeAccent
    @AppStorage("opacity") private var opacity = 0.72
    @AppStorage("meters") private var meters = false

    @State private var drawerSize: ChatDrawerSize = .compact
    @State private var dragFraction: CGFloat? = nil
    @State private var composerHeight: CGFloat = 64
    @State private var showTouchBubble = false
    @State private var lastReplyID = ""
    @State private var lastMessageID = ""
    @State private var bubbleDismissTask: Task<Void, Never>?

    private var activeFraction: CGFloat {
        dragFraction ?? drawerSize.fraction
    }

    private var visibleMeters: Bool {
        meters && !(textSize.isAccessibilitySize && drawerSize != .compact)
    }

    var body: some View {
        let palette = app.activePalette
        let glowColor = palette?.accent?.color ?? themeAccent

        ZStack {
            // Layer 0 & 1: Fixed full-stage background + motionless interactive portrait
            // Immune to drawer expansion and keyboard presentation so the character never shifts.
            ZStack {
                RadialGradient(
                    colors: [glowColor.opacity(0.18), Color.pocketBackground],
                    center: .center, startRadius: 20, endRadius: 420
                )
                .ignoresSafeArea()

                if let group = app.current.flatMap({ app.collectionPack(for: $0) }) {
                    SceneBackground(group: group)
                        .ignoresSafeArea()
                }

                if let images = app.textures {
                    Portrait(
                        frame: app.player.frame,
                        textures: images,
                        started: app.player.started,
                        tracks: app.player.tracks,
                        active: app.tab == .stage && app.path.isEmpty && !app.showingWardrobe && drawerSize != .full
                    ) { pt in
                        #if os(iOS)
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        #endif
                        app.touch(pt)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, visibleMeters ? 68 : 8)
                    .padding(.bottom, 128)
                    .animation(reduced ? nil : .snappy, value: visibleMeters)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(app.view.string("name"))
                    .accessibilityAction(named: "展开对话") { setDrawer(.half) }
                    .accessibilityAction(named: "喂食") { app.command("role.action", ["action": "feed"]) }
                    .accessibilityAction(named: "玩耍") { app.command("role.action", ["action": "play"]) }
                }
            }
            .ignoresSafeArea(.keyboard)

            // Layer 2: Top animated status meters pill
            VStack {
                if visibleMeters {
                    Meters()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .frame(maxWidth: 540)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
            }
            .ignoresSafeArea(.keyboard)
            .allowsHitTesting(false)
            .animation(reduced ? nil : .snappy, value: visibleMeters)

            // Layer 3: Translucent draggable chat drawer + floating touch-reply bubble above it
            GeometryReader { geo in
                let topClearance: CGFloat = visibleMeters ? 68 : 8
                let handleHeight: CGFloat = 52
                let compactHeight = handleHeight + max(56, composerHeight)
                let maxDrawerHeight = max(compactHeight, geo.size.height - topClearance)
                let expandable = max(1, maxDrawerHeight - compactHeight)
                let drawerHeight = min(maxDrawerHeight, compactHeight + expandable * activeFraction)
                let sheetAlpha = opaque ? 1.0 : max(0.0, min(1.0, opacity))
                let drawerWidth = geo.size.width >= 760 ? min(600, geo.size.width * 0.72) : geo.size.width

                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    // Floating touch-reply or compact-streaming speech bubble anchored above the drawer
                    let showBubbleNow =
                        (drawerSize == .compact && !app.streaming.isEmpty)
                        || (activeFraction < 0.72 && showTouchBubble && app.sending.isEmpty && !app.bubble.isEmpty)
                    if showBubbleNow {
                        Button {
                            withAnimation(reduced ? nil : .snappy) { showTouchBubble = false }
                        } label: {
                            ViewThatFits(in: .vertical) {
                                Text(app.bubble).fixedSize(horizontal: false, vertical: true)
                                ScrollView { Text(app.bubble).textSelection(.enabled) }
                            }
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                            .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                            .frame(maxWidth: min(400, geo.size.width - 32), maxHeight: 130, alignment: .top)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 10)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                    }

                    // Translucent Chat Drawer Sheet (aligned with Android ChatDrawer)
                    VStack(spacing: 0) {
                        drawerHandleBar(expandable: expandable, handleHeight: handleHeight)

                        if activeFraction > 0.02 {
                            TranscriptView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .opacity(min(1, Double(activeFraction / 0.18)))
                                .clipped()
                        }

                        Composer(
                            sessions: { app.open(.sessions) },
                            onSendExpand: {
                                if drawerSize == .compact { setDrawer(.half) }
                            }
                        )
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            composerHeight = $0
                        }
                    }
                    .frame(width: drawerWidth, height: activeFraction > 0.01 ? drawerHeight : nil, alignment: .bottom)
                    .background {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 26, bottomLeadingRadius: 0,
                            bottomTrailingRadius: 0, topTrailingRadius: 26
                        )
                        .fill(Color.pocketBackground.opacity(sheetAlpha))
                        .ignoresSafeArea(edges: .bottom)
                    }
                    .overlay(alignment: .top) {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 26, bottomLeadingRadius: 0,
                            bottomTrailingRadius: 0, topTrailingRadius: 26
                        )
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .onAppear {
            syncFromAppState()
            lastReplyID = app.view.string("replyId")
            lastMessageID = app.view.rows("messages").last?.string("id") ?? ""
        }
        .onChange(of: app.showingConversation) { _, wantOpen in
            if wantOpen && drawerSize == .compact {
                setDrawer(.half)
            } else if !wantOpen && drawerSize != .compact {
                setDrawer(.compact)
            }
        }
        .onChange(of: app.view.string("replyId")) { _, newReply in
            let newMsg = app.view.rows("messages").last?.string("id") ?? ""
            let isTouchOrCompact = drawerSize == .compact || newMsg == lastMessageID
            if !newReply.isEmpty && newReply != lastReplyID && !app.bubble.isEmpty && isTouchOrCompact {
                withAnimation(reduced ? nil : .snappy) { showTouchBubble = true }
                bubbleDismissTask?.cancel()
                let duration = min(12.0, max(4.2, 2.0 + Double(app.bubble.count) * 0.22))
                bubbleDismissTask = Task {
                    try? await Task.sleep(for: .seconds(duration))
                    if !Task.isCancelled {
                        withAnimation(reduced ? nil : .easeOut(duration: 0.25)) { showTouchBubble = false }
                    }
                }
            }
            lastReplyID = newReply
            lastMessageID = newMsg
        }
        .onDisappear {
            bubbleDismissTask?.cancel()
        }
    }

    private func syncFromAppState() {
        if app.showingConversation && drawerSize == .compact {
            drawerSize = .half
            app.refreshAutoSuggestionsIfNeeded()
        } else if !app.showingConversation && drawerSize != .compact {
            drawerSize = .compact
        }
    }

    private func setDrawer(_ next: ChatDrawerSize) {
        let changed = next != drawerSize
        withAnimation(reduced ? nil : .snappy(duration: 0.28)) {
            drawerSize = next
            dragFraction = nil
        }
        if changed {
            #if os(iOS)
                UISelectionFeedbackGenerator().selectionChanged()
            #endif
        }
        let open = next != .compact
        if app.showingConversation != open { app.showingConversation = open }
        if open {
            app.refreshAutoSuggestionsIfNeeded()
        } else {
            app.clearAssistSuggestions()
        }
    }

    private func drawerHandleBar(expandable: CGFloat, handleHeight: CGFloat) -> some View {
        VStack(spacing: 4) {
            Capsule()
                .fill(Color.secondary.opacity(0.38))
                .frame(width: 36, height: 4)
                .padding(.top, 7)

            HStack(spacing: 8) {
                Button {
                    app.open(.sessions)
                } label: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.body.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(app.busy)
                .tooltipIcon("管理会话", systemImage: "bubble.left.and.text.bubble.right")

                HStack(spacing: 6) {
                    Text(app.view.object("session").string("title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !app.service.enabled {
                        Text("本地")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    setDrawer(drawerSize.next)
                } label: {
                    Text(drawerSize.nextLabel)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(themeAccent.opacity(0.14), in: Capsule())
                        .foregroundStyle(themeAccent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
        }
        .frame(height: handleHeight)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    let base = drawerSize.fraction
                    let next = base - value.translation.height / expandable
                    dragFraction = min(1.0, max(0.0, next))
                }
                .onEnded { value in
                    let current = dragFraction ?? drawerSize.fraction
                    let predicted = current - (value.predictedEndTranslation.height - value.translation.height) / expandable
                    let deltaVelocity = value.predictedEndTranslation.height - value.translation.height
                    let next: ChatDrawerSize
                    if deltaVelocity < -140 {
                        next = current < 0.45 ? .half : .full
                    } else if deltaVelocity > 140 {
                        next = current > 0.55 ? .half : .compact
                    } else if predicted < 0.25 {
                        next = .compact
                    } else if predicted < 0.75 {
                        next = .half
                    } else {
                        next = .full
                    }
                    setDrawer(next)
                }
        )
    }
}

private struct Composer: View {
    @Environment(Pocket.self) private var app
    @State private var addingAction = false
    @State private var assist: Assistance?
    @FocusState private var focused: Bool
    let sessions: () -> Void
    var onSendExpand: (() -> Void)? = nil

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 6) {
            // Auto reply suggestion chips
            if !app.suggestedReplies.isEmpty && app.draft.isEmpty && app.action.isEmpty && !app.busy {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(app.suggestedReplies, id: \.self) { reply in
                            Button {
                                #if os(iOS)
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                #endif
                                app.draft = reply
                                onSendExpand?()
                                app.send()
                            } label: {
                                Label(reply, systemImage: "sparkles")
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(.regularMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Debounced draft completion hint bar
            if !app.draftCompletion.isEmpty && !app.busy {
                HStack(spacing: 8) {
                    Button {
                        #if os(iOS)
                            UISelectionFeedbackGenerator().selectionChanged()
                        #endif
                        app.acceptCompletion()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "wand.and.stars")
                                .font(.caption)
                                .foregroundStyle(.tint)
                            Text("补全：\(app.draftCompletion)")
                                .font(.caption)
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            Text("采纳")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)

                    Button("忽略补全", systemImage: "xmark.circle.fill") {
                        app.draftCompletion = ""
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .tooltipIcon("忽略补全", systemImage: "xmark.circle.fill")
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if addingAction || !app.action.isEmpty {
                HStack {
                    Image(systemName: "figure.walk")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("描述附加动作（如：递上一杯热茶）", text: $app.action, axis: .vertical).lineLimit(1...3)
                    Button("移除动作", systemImage: "xmark.circle.fill") {
                        app.action = ""
                        addingAction = false
                    }
                    .labelStyle(.iconOnly)
                    .tooltipIcon("移除动作", systemImage: "xmark.circle.fill")
                }
                .padding(.leading, 14)
                .disabled(app.busy)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }

            HStack(alignment: .bottom, spacing: 6) {
                Menu {
                    Button("添加附加动作", systemImage: "figure.walk") { addingAction = true }
                    AssistanceMenu(selection: $assist)
                    Button("会话管理", systemImage: "bubble.left.and.text.bubble.right", action: sessions)
                } label: {
                    Label("对话选项", systemImage: "plus").labelStyle(.iconOnly)
                }
                .tooltipIcon("对话选项", systemImage: "plus")
                .disabled(app.busy).glassEffect(.regular.interactive(), in: .circle)
                .modifier(AssistanceDialogs(selection: $assist))

                HStack(alignment: .bottom, spacing: 2) {
                    TextField("说点什么…", text: $app.draft, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...4).focused($focused).disabled(app.busy)
                        .padding(.vertical, 11).padding(.leading, 16)
                        .onChange(of: app.draft) { _, newValue in
                            if newValue.isEmpty {
                                app.draftCompletion = ""
                                app.refreshAutoSuggestionsIfNeeded()
                            } else {
                                app.suggestedReplies = []
                                app.scheduleDraftCompletion()
                            }
                        }
                    Button {
                        #if os(iOS)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        #endif
                        onSendExpand?()
                        app.send()
                    } label: {
                        if app.busy {
                            ProgressView().frame(width: 44, height: 44)
                        } else {
                            Label("发送", systemImage: "arrow.up.circle.fill").labelStyle(.iconOnly).font(.title).frame(
                                width: 44, height: 44)
                        }
                    }
                    .tooltipIcon("发送", systemImage: "arrow.up.circle.fill", minTouchTarget: false)
                    .disabled(
                        app.busy || (app.draft + app.action).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.glassEffect(.regular, in: .rect(cornerRadius: 23))
            }
        }
    }
}

/// Standalone full-screen conversation used by Direct Chat (`Page.direct` and inactive character sheets).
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
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                        Text(app.view.object("session").string("title"))
                            .lineLimit(1)
                            .font(.headline)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(app.busy)
                .accessibilityHint("管理会话")

                Spacer()

                if !app.service.enabled {
                    Text("本地对话")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if let close {
                    Button(action: close) {
                        Label("收起对话", systemImage: "xmark.circle.fill").labelStyle(.iconOnly).font(.title2)
                    }
                    .foregroundStyle(.secondary)
                    .tooltipIcon("收起对话", systemImage: "xmark.circle.fill")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, sessions == nil ? 0 : 10)

            TranscriptView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Composer(sessions: manage).padding(.horizontal, 12).padding(.bottom, 6).frame(maxWidth: 680)
        }
        .frame(maxWidth: 800)
        .onAppear { app.refreshAutoSuggestionsIfNeeded() }
    }
}

private struct TranscriptView: View {
    @Environment(Pocket.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.themeAccent) private var themeAccent
    @AppStorage("useCollectionPalette") private var usePalette = true

    var body: some View {
        let offset = Int(app.view.number("historyOffset"))
        let rows = app.view.rows(offset > 0 ? "historyPage" : "messages")
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if offset + rows.count < Int(app.view.number("historyTotal")) {
                        Button("查看更早消息", systemImage: "clock.arrow.circlepath") {
                            app.command("session.history", ["offset": offset + rows.count])
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                    ForEach(rows.indices, id: \.self) { i in
                        let row = rows[i]
                        let isEvent = row.string("kind") == "event"
                        message(row.string("text"), user: row.string("role") == "user", proactive: isEvent)
                            .contextMenu {
                                if row.string("role") == "user" && !app.service.memory.isEmpty {
                                    Button("整理为记忆", systemImage: "brain.head.profile") {
                                        app.command(
                                            "memory.remember",
                                            [
                                                "sourceId": row.string("id"),
                                                "sessionId": app.view.object("session").string("id"),
                                            ])
                                    }
                                }
                                Button("复制", systemImage: "doc.on.doc") {
                                    #if os(iOS)
                                        UIPasteboard.general.string = row.string("text")
                                    #endif
                                }
                            }
                    }
                    if offset > 0 {
                        Button("回到最新消息") { app.command("session.history", ["offset": 0]) }
                            .font(.caption)
                            .buttonStyle(.bordered)
                    }
                    if !app.sending.isEmpty { message(app.sending, user: true, proactive: false) }
                    if !app.streaming.isEmpty {
                        message(app.streaming, user: false, proactive: false)
                    } else if app.busy && !app.sending.isEmpty {
                        TypingIndicator()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if rows.isEmpty && app.sending.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "hand.wave")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("和 \(app.view.string("name")) 聊聊吧")
                                .font(.subheadline.weight(.medium))
                            Text("拖动抽屉上沿调整高度，点 + 可添加附加动作")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 32)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: app.view.rows("messages").last?.string("id")) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: app.streaming) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: app.busy) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: offset) { if offset == 0 { proxy.scrollTo("end", anchor: .bottom) } }
        }
    }

    private func message(_ text: String, user: Bool, proactive: Bool) -> some View {
        let palette = usePalette ? app.activePalette : nil
        let isDark = scheme == .dark
        let fallbackUserFg = ThemeAccentColorMath.readableForeground(
            on: isDark ? app.themeAccentPair.darkHex : app.themeAccentPair.lightHex)
        let bg: Color = user
            ? (palette?.userBubbleFill(dark: isDark) ?? themeAccent)
            : (palette?.assistantBubbleFill(dark: isDark)
                ?? (isDark ? Color.white.opacity(0.14) : Color.pocketBackground.opacity(0.86)))
        let fg: Color = user
            ? (palette?.userBubbleText(dark: isDark) ?? Color(red: fallbackUserFg.r, green: fallbackUserFg.g, blue: fallbackUserFg.b))
            : (palette?.assistantBubbleText(dark: isDark) ?? .primary)

        return VStack(alignment: user ? .trailing : .leading, spacing: 3) {
            if proactive {
                Label("主动关心", systemImage: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(.pink)
                    .padding(.horizontal, 4)
            }
            Text(text)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundStyle(fg)
                .background(
                    bg,
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: 20,
                        bottomLeadingRadius: user ? 20 : 6,
                        bottomTrailingRadius: user ? 6 : 20,
                        topTrailingRadius: 20
                    )
                )
                .accessibilityLabel((user ? "我，" : app.view.string("name") + "，") + text)
        }
        .padding(user ? .leading : .trailing, 44)
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }
}

private struct TypingIndicator: View {
    @State private var phase = 0

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(.secondary.opacity(phase == idx ? 0.85 : 0.30))
                    .frame(width: 7, height: 7)
                    .scaleEffect(phase == idx ? 1.15 : 0.85)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.secondary.opacity(0.14), in: Capsule())
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(320))
                withAnimation(.easeInOut(duration: 0.25)) {
                    phase = (phase + 1) % 3
                }
            }
        }
    }
}
