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
    @Environment(GuideController.self) private var guide
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.themeAccent) private var themeAccent
    @AppStorage("opacity") private var opacity = 0.72
    @AppStorage("meters") private var meters = false

    @State private var drawerSize: ChatDrawerSize = .compact
    @State private var dragFraction: CGFloat? = nil
    @State private var composerHeight: CGFloat = 64
    @State private var timelineExpanded = false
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
                    .overlay {
                        GeometryReader { proxy in
                            Color.clear
                                .frame(width: min(proxy.size.width, 240), height: min(proxy.size.height, 260))
                                .guideTarget("companion-stage")
                                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                        }
                        .allowsHitTesting(false)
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
                            .guideTarget("companion-drawer-handle")

                        if activeFraction > 0.02 {
                            if app.hasStoryTimeline {
                                StoryTimelineStrip(expanded: $timelineExpanded)
                            }
                            TranscriptView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .opacity(min(1, Double(activeFraction / 0.18)))
                                .clipped()
                        }

                        Composer(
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
        .task(id: "stage-\(app.current?.id ?? "")-\(drawerSize.rawValue)-\(guide.skipped)-\(guide.dismissed.count)") {
            guard guide.isEligible(.companion), app.page == .stage, drawerSize != .full else { return }
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            guide.startIfEligible(.companion, steps: [
                GuideStep(
                    targetID: "companion-stage",
                    title: "轻触角色互动",
                    body: "点击角色不同部位可以触发动作与台词回应，离线也能使用角色包内置台词"
                ),
                GuideStep(
                    targetID: "companion-drawer-handle",
                    title: "展开对话抽屉",
                    body: "向上拖动或点击右侧按钮展开完整对话，也可以在这里管理会话或切换故事进度"
                ),
                GuideStep(
                    targetID: "companion-menu-btn",
                    title: "陪伴菜单",
                    body: "点击右上角随时打开衣柜换装、切换陪伴背景、管理长期记忆与单角色「角色设置」"
                ),
            ])
        }
        .task(id: "stage-story-\(app.hasStoryTimeline)-\(drawerSize.rawValue)-\(guide.skipped)-\(guide.dismissed.count)") {
            guard app.hasStoryTimeline, drawerSize != .compact, guide.isEligible(.story),
                (!guide.isEligible(.companion) || drawerSize == .full), app.page == .stage else { return }
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            guide.startIfEligible(.story, steps: [
                GuideStep(
                    targetID: "story-timeline-pill",
                    title: "选择故事进度",
                    body: "选择剧情节点，或随时切回「日常陪伴」。剧情对话和日常记忆分开保存"
                ),
            ])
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
            guide.cancel(.companion)
            guide.cancel(.story)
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

private extension Pocket {
    var conversationName: String {
        let name = current?.name ?? view.string("name")
        return name.isEmpty ? "对方" : name
    }
}

private struct Composer: View {
    @Environment(Pocket.self) private var app
    @State private var addingAction = false
    @State private var sharing = false
    @State private var assist: Assistance?
    @FocusState private var focused: Bool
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
                    TextField("附加动作", text: $app.action, prompt: Text("例如：递给对方一杯热茶"), axis: .vertical)
                        .lineLimit(1...3)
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
                    Button(
                        addingAction || !app.action.isEmpty ? "收起附加动作" : "添加附加动作",
                        systemImage: "figure.walk"
                    ) {
                        if addingAction || !app.action.isEmpty {
                            app.action = ""
                            addingAction = false
                        } else {
                            addingAction = true
                        }
                    }
                    Button("分享对话", systemImage: "square.and.arrow.up") { sharing = true }
                        .disabled(app.current == nil)
                    AssistanceMenu(selection: $assist)
                } label: {
                    Label("对话选项", systemImage: "plus").labelStyle(.iconOnly)
                }
                .tooltipIcon("对话选项", systemImage: "plus")
                .disabled(app.busy).glassEffect(.regular.interactive(), in: .circle)
                .modifier(AssistanceDialogs(selection: $assist))
                .sheet(isPresented: $sharing) {
                    if let pack = app.current {
                        let sessionObj = app.view.object("session")
                        ChatShareSheet(
                            source: ChatFiles(
                                file: app.profile(pack),
                                owner: pack.identity,
                                session: sessionObj.string("id"),
                                name: pack.name,
                                user: String(localized: "我"),
                                avatar: pack.avatar
                            ),
                            sessionTitle: sessionObj.string("title")
                        )
                        .environment(app)
                    }
                }

                HStack(alignment: .bottom, spacing: 2) {
                    TextField("和 \(app.conversationName) 说句话…", text: $app.draft, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...4).focused($focused).disabled(!app.canSendMessage)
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
                        if !app.canSendMessage {
                            ProgressView().frame(width: 44, height: 44)
                        } else {
                            Label("发送", systemImage: "arrow.up.circle.fill").labelStyle(.iconOnly).font(.title).frame(
                                width: 44, height: 44)
                        }
                    }
                    .tooltipIcon("发送", systemImage: "arrow.up.circle.fill", minTouchTarget: false)
                    .disabled(
                        !app.canSendMessage || (app.draft + app.action).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.glassEffect(.regular, in: .rect(cornerRadius: 23))
            }
        }
    }
}

/// Standalone full-screen conversation used by Direct Chat (`Page.direct` and inactive character sheets).
struct Conversation: View {
    @Environment(Pocket.self) private var app
    @Environment(GuideController.self) private var guide
    @State private var timelineExpanded = false
    var inSheet = false
    var close: (() -> Void)?
    var sessions: (() -> Void)?

    private func manage() {
        if let sessions { sessions() } else { app.open(.sessions) }
    }

    private var headerPlacement: ToolbarItemPlacement {
        #if os(iOS)
            .topBarLeading
        #else
            .principal
        #endif
    }

    private var headerSubtitle: String {
        if app.busy && !app.sending.isEmpty { return "正在输入…" }
        let title = app.view.object("session").string("title")
        if !title.isEmpty { return title }
        if !app.service.enabled { return "本地对话" }
        return app.current != nil ? "陪伴中" : ""
    }

    private var headerAvatar: some View {
        ZStack(alignment: .bottomTrailing) {
            if let url = app.current?.avatar, let img = Textures.decode(url, maxSize: 108) {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Text(String(app.conversationName.prefix(1)))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
            }
            if app.current != nil {
                Circle()
                    .fill(app.service.enabled ? Color.green : Color.accentColor)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.pocketBackground, lineWidth: 1.5))
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if app.hasStoryTimeline {
                StoryTimelineStrip(expanded: $timelineExpanded)
            }
            TranscriptView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Composer()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .frame(maxWidth: 680)
        }
        .frame(maxWidth: 800)
        .task(id: "chat-story-\(app.hasStoryTimeline)-\(guide.skipped)-\(guide.dismissed.count)") {
            guard app.hasStoryTimeline, guide.isEligible(.story), inSheet || app.page == .direct else { return }
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            guide.startIfEligible(.story, steps: [
                GuideStep(
                    targetID: "story-timeline-pill",
                    title: "选择故事进度",
                    body: "选择剧情节点，或随时切回「日常陪伴」。剧情对话和日常记忆分开保存"
                ),
            ], inSheet: inSheet)
        }
        .onDisappear { if guide.activeSheet == inSheet { guide.cancel(.story) } }
        .compactTitle()
        .toolbar {
            ToolbarItem(placement: headerPlacement) {
                HStack(spacing: 10) {
                    headerAvatar.accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.conversationName)
                            .font(.headline)
                            .lineLimit(1)
                        if !headerSubtitle.isEmpty {
                            Text(headerSubtitle)
                                .font(.caption2)
                                .foregroundStyle(app.busy && !app.sending.isEmpty ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: 140, alignment: .leading)
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            #if os(iOS)
                .sharedBackgroundVisibility(.hidden)
            #endif
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 4) {
                    Button(action: manage) {
                        Label("管理会话", systemImage: "bubble.left.and.text.bubble.right")
                            .labelStyle(.iconOnly)
                    }
                    .tooltipIcon("管理会话", systemImage: "bubble.left.and.text.bubble.right")
                    .disabled(app.busy)

                    if let close {
                        Button(action: close) {
                            Label("收起对话", systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly)
                                .font(.title3)
                        }
                        .foregroundStyle(.secondary)
                        .tooltipIcon("收起对话", systemImage: "xmark.circle.fill")
                    }
                }
            }
        }
        .onAppear { app.refreshAutoSuggestionsIfNeeded() }
    }
}

private struct TranscriptDebugItem: Identifiable {
    let id: String
    let formattedText: String
    let rawJSON: String
}

private struct TranscriptDebugMetrics: View {
    let durationMs: Double?
    let inputTokens: Int?
    let outputTokens: Int?
    let totalTokens: Int?

    var hasAny: Bool {
        durationMs != nil || inputTokens != nil || outputTokens != nil || totalTokens != nil
    }

    static func parse(from row: JSON) -> TranscriptDebugMetrics {
        let debug = row.object("debug")
        let usage = row.object("usage").isEmpty ? debug.object("usage") : row.object("usage")
        let meta = row.object("meta")

        func pickDouble(_ values: [Any?]) -> Double? {
            for v in values {
                if let n = v as? NSNumber { return n.doubleValue }
                if let s = v as? String, let d = Double(s) { return d }
            }
            return nil
        }

        func pickInt(_ values: [Any?]) -> Int? {
            for v in values {
                if let n = v as? NSNumber, n.intValue >= 0 { return n.intValue }
                if let s = v as? String, let i = Int(s), i >= 0 { return i }
            }
            return nil
        }

        let duration = pickDouble([
            row["durationMs"], row["elapsedMs"], row["latencyMs"],
            debug["durationMs"], meta["durationMs"],
        ])
        let inTok = pickInt([
            row["inputTokens"], row["promptTokens"],
            usage["promptTokens"], usage["inputTokens"], usage["prompt_tokens"], usage["input_tokens"],
        ])
        let outTok = pickInt([
            row["outputTokens"], row["completionTokens"],
            usage["completionTokens"], usage["outputTokens"], usage["completion_tokens"], usage["output_tokens"],
        ])
        var total = pickInt([row["totalTokens"], usage["totalTokens"], usage["total_tokens"]])
        if total == nil, let inTok, let outTok, inTok <= Int.max - outTok {
            total = inTok + outTok
        }
        return TranscriptDebugMetrics(durationMs: duration, inputTokens: inTok, outputTokens: outTok, totalTokens: total)
    }

    var durationLabel: String? {
        guard let durationMs else { return nil }
        if durationMs >= 1000 {
            return String(format: "%.1fs", durationMs / 1000.0)
        }
        return "\(Int(durationMs))ms"
    }

    private func tokenLabel(_ count: Int) -> String {
        let number = IntegerFormatStyle<Int>(locale: Locale(identifier: "en_US"))
        if count < 10_000 { return count.formatted(number) }
        return count.formatted(number.notation(.compactName).precision(.fractionLength(0...1))
            .rounded(rule: .toNearestOrAwayFromZero)).lowercased()
    }

    @ViewBuilder private var labels: some View {
        if let durationLabel {
            HStack(spacing: 2) {
                Image(systemName: "clock")
                Text(durationLabel)
            }
        }
        if let inputTokens { tokenMetric(inputTokens, icon: "arrow.up") }
        if let outputTokens { tokenMetric(outputTokens, icon: "arrow.down") }
        if let totalTokens { tokenMetric(totalTokens, icon: "sum") }
    }

    private func tokenMetric(_ count: Int, icon: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: icon)
            Text(verbatim: tokenLabel(count))
        }
        .accessibilityValue(Text(verbatim: count.formatted()))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { labels }
            VStack(alignment: .leading, spacing: 2) { labels }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary.opacity(0.75))
    }
}

func formatImDividerTime(_ ms: Double) -> String {
    guard ms > 0 else { return "" }
    let date = Date(timeIntervalSince1970: ms / 1000.0)
    let cal = Calendar.current
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    if cal.isDateInToday(date) {
        f.dateFormat = "HH:mm"
    } else if cal.isDateInYesterday(date) {
        f.dateFormat = "'昨天' HH:mm"
    } else {
        f.dateFormat = "M月d日 HH:mm"
    }
    return f.string(from: date)
}

private func prettyJSONString(_ row: JSON) -> String {
    guard JSONSerialization.isValidJSONObject(row),
          let data = try? JSONSerialization.data(withJSONObject: row, options: [.prettyPrinted, .sortedKeys]),
          let text = String(data: data, encoding: .utf8) else {
        return String(describing: row)
    }
    return text
}

private struct TranscriptView: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent
    @AppStorage("showChatDebugInfo") private var showChatDebugInfo = false
    private let endSpacing: CGFloat = 8
    @State private var atBottom = true
    @State private var debugItem: TranscriptDebugItem?

    var body: some View {
        let offset = Int(app.view.number("historyOffset"))
        let rows = app.view.rows(offset > 0 ? "historyPage" : "messages")
        ScrollViewReader { proxy in
            VStack(alignment: .trailing, spacing: 0) {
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
                            let rowStoryKey = row.string("storyKey")
                            let prevStoryKey = i > 0 ? rows[i - 1].string("storyKey") : ""
                            let showStoryDivider = i == 0 ? !rowStoryKey.isEmpty : rowStoryKey != prevStoryKey
                            let timeMs = row.number("time")
                            let prevTimeMs = i > 0 ? rows[i - 1].number("time") : 0
                            let showDivider = timeMs > 0 && (prevTimeMs <= 0 || timeMs - prevTimeMs >= 5 * 60 * 1000)
                            let metrics = TranscriptDebugMetrics.parse(from: row)
                            let isUser = row.string("role") == "user"

                            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                                if showStoryDivider {
                                    let storyTitle = formatStoryLabel(row.string("storyLabel"))
                                    Text(storyTitle.isEmpty ? "日常陪伴" : storyTitle)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(rowStoryKey.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(themeAccent))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 3)
                                        .background(
                                            rowStoryKey.isEmpty ? Color.secondary.opacity(0.14) : themeAccent.opacity(0.14),
                                            in: Capsule()
                                        )
                                        .frame(maxWidth: .infinity, alignment: .center)
                                        .padding(.vertical, 3)
                                }
                                if showDivider {
                                    Text(formatImDividerTime(timeMs))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 3)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                        .frame(maxWidth: .infinity, alignment: .center)
                                        .padding(.vertical, 4)
                                }

                                message(row.string("text"), user: isUser, proactive: isEvent)
                                    .contextMenu {
                                        if isUser && rowStoryKey.isEmpty && !app.service.memory.isEmpty {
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
                                        Button("显示调试信息", systemImage: "ladybug") {
                                            debugItem = TranscriptDebugItem(
                                                id: row.string("id"),
                                                formattedText: row.string("text"),
                                                rawJSON: prettyJSONString(row)
                                            )
                                        }
                                    }

                                if showChatDebugInfo && metrics.hasAny {
                                    metrics
                                        .padding(.horizontal, 6)
                                        .padding(isUser ? .leading : .trailing, 44)
                                }
                            }
                        }
                        if offset > 0 {
                            Button("回到最新消息") { app.command("session.history", ["offset": 0]) }
                                .font(.caption)
                                .buttonStyle(.bordered)
                        }
                        ForEach(app.outgoing) { item in
                            message([item.action, item.text].filter { !$0.isEmpty }.joined(separator: " "), user: true, proactive: false)
                        }
                        if !app.busy && offset == 0 && rows.last?.string("role") == "user" &&
                            rows.last?.string("storyKey") == app.view.object("session").string("storyKey") {
                            Button("重试回复") { app.retryMessage() }.buttonStyle(.bordered)
                        }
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
                                Text("和 \(app.conversationName) 聊聊吧")
                                    .font(.subheadline.weight(.medium))
                                Text("发句话即可开始对话，点 + 可添加附加动作")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 32)
                        }
                        Color.clear.frame(height: endSpacing).id("end")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                // Follow the latest message through keyboard and composer resizing only while at the end.
                .defaultScrollAnchor(atBottom ? .bottom : nil, for: .sizeChanges)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.visibleRect.maxY >= geometry.contentSize.height - endSpacing
                } action: { _, visible in
                    atBottom = visible
                }
                .onChange(of: app.view.rows("messages").last?.string("id")) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: app.streaming) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: app.busy) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: offset) { if offset == 0 { proxy.scrollTo("end", anchor: .bottom) } }

                if !atBottom || offset > 0 {
                    Button {
                        if offset > 0 {
                            app.command("session.history", ["offset": 0])
                        }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("end", anchor: .bottom)
                        }
                    } label: {
                        Label("回到底部", systemImage: "arrow.down")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("回到底部")
                    .padding(.trailing, 14)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .sheet(item: $debugItem) { item in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("格式化内容")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(item.formattedText)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text("原始数据与模型返回")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(item.rawJSON)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                        .padding(16)
                    }
                    .navigationTitle("消息调试信息")
                    .compactTitle()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { debugItem = nil }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button("复制原始") {
                                #if os(iOS)
                                    UIPasteboard.general.string = item.rawJSON
                                #endif
                            }
                        }
                    }
                }
            }
        }
    }

    private func message(_ text: String, user: Bool, proactive: Bool) -> some View {
        ChatBubble(text: text, user: user, speaker: app.view.string("name"), proactive: proactive, useCharacterPalette: true)
            .textSelection(.enabled)
    }
}

struct ChatBubble: View {
    @Environment(Pocket.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.themeAccent) private var themeAccent
    @AppStorage("useCollectionPalette") private var usePalette = true
    let text: String
    let user: Bool
    let speaker: String
    var proactive = false
    var useCharacterPalette = false

    var body: some View {
        let palette = useCharacterPalette && usePalette ? app.activePalette : nil
        let isDark = scheme == .dark
        let fallbackUserFg = ThemeAccentColorMath.readableForeground(
            on: isDark ? app.themeAccentPair.darkHex : app.themeAccentPair.lightHex)
        let bg: Color = user
            ? (palette?.userBubbleFill(dark: isDark) ?? themeAccent)
            : (palette?.assistantBubbleFill(dark: isDark)
                ?? (isDark ? Color.white.opacity(0.14) : Color.pocketGroupedBackground.opacity(0.94)))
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
                .accessibilityLabel((user ? "我，" : speaker + "，") + text)
        }
        .padding(user ? .leading : .trailing, 44)
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }
}

struct TypingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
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
        .accessibilityLabel("正在输入…")
        .task(id: reducedMotion) {
            guard !reducedMotion else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    phase = (phase + 1) % 3
                }
            }
        }
    }
}
