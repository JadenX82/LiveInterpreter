import SwiftUI

/// 「对话」页：面对面的双向实时同传。
/// 顶部语言标签（中文 ⇄ 对方语言，对方可切换），中间左右气泡显示实时字幕，
/// 中央大按钮开始 / 结束对话；译文中文走右耳、外语走左耳分声道播报。
struct ConversationView: View {
    @ObservedObject var conversation: ConversationController
    let onBack: () -> Void

    /// 当前展开语言选择弹层的一侧；nil 表示未展开。
    @State private var languagePickerSide: LanguagePickerSide?
    @State private var headerProgress: CGFloat = 0
    /// 两侧语言块统一高度，避免中文与英文行高不同导致左右一高一低。
    @ScaledMetric(relativeTo: .headline) private var languageChipHeight: CGFloat = 54

    var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                languageBar
                Divider()
                    .opacity(0.3)

                conversationList
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageHeader(title: "对话翻译", onBack: onBack, backdrop: .plain, scrollProgress: headerProgress)
        }
        .safeAreaInset(edge: .bottom) {
            controlBar
        }
        .languagePickerOverlay(
            side: $languagePickerSide,
            title: { $0 == .source ? "选择我的语言" : "选择对方语言" },
            subtitle: { $0 == .source ? "我说话时使用、并翻译成对方语言" : "对方说话时使用、并翻译成我的语言" },
            options: { _ in LanguageChoice.conversationCases },
            selected: { $0 == .source ? conversation.myChoice : conversation.otherChoice },
            onSelect: { side, choice in
                if side == .source {
                    conversation.selectMyLanguage(choice)
                } else {
                    conversation.selectOtherLanguage(choice)
                }
            }
        )
    }

    // MARK: - 背景

    private var background: some View {
        Color(uiColor: .systemBackground)
            .ignoresSafeArea()
    }

    // MARK: - 语言栏

    private var languageBar: some View {
        HStack(spacing: 12) {
            Button {
                languagePickerSide = .source
            } label: {
                languageLabel(
                    conversation.myLanguage.displayName,
                    native: conversation.myLanguage.nativeName,
                    emphasized: true
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .disabled(conversation.isBusy)
            .opacity(conversation.isBusy ? 0.55 : 1)
            .accessibilityLabel("我的语言：\(conversation.myLanguage.displayName)")
            .accessibilityHint("点按打开语言选择面板")

            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)

            Button {
                languagePickerSide = .target
            } label: {
                languageLabel(
                    conversation.otherLanguage.displayName,
                    native: conversation.otherLanguage.nativeName,
                    emphasized: false
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .disabled(conversation.isBusy)
            .opacity(conversation.isBusy ? 0.55 : 1)
            .accessibilityLabel("对方语言：\(conversation.otherLanguage.displayName)")
            .accessibilityHint("点按打开语言选择面板")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func languageLabel(_ title: String, native: String, emphasized: Bool) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(emphasized ? Palette.teal : Color.primary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Text(native)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: languageChipHeight)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 对话列表

    private var conversationList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if conversation.turns.isEmpty && conversation.liveText.isEmpty {
                        emptyState
                    }

                    ForEach(conversation.turns) { turn in
                        turnBubble(turn)
                            .id(turn.id)
                    }

                    if !conversation.liveText.isEmpty {
                        liveBubble
                            .id("live")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                headerScrollProgress(for: geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, progress in
                headerProgress = progress
            }
            .onChange(of: conversation.turns.count) { _, _ in
                scrollToBottom(proxy)
            }
            .onChange(of: conversation.liveText) { _, _ in
                scrollToBottom(proxy)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 60)
            Image(systemName: "person.2.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text("把手机放在两人中间\n一人戴一只耳机")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("点下方按钮开始，双方说话会自动识别并互译。")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Spacer(minLength: 60)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func turnBubble(_ turn: ConversationController.Turn) -> some View {
        HStack {
            if turn.isMine { Spacer(minLength: 48) }
            VStack(alignment: turn.isMine ? .trailing : .leading, spacing: 5) {
                Text(turn.source)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(turn.translation)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(turn.isMine ? .trailing : .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(turn.isMine
                          ? Palette.teal.opacity(0.16)
                          : Color(uiColor: .secondarySystemBackground))
            )
            if !turn.isMine { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity, alignment: turn.isMine ? .trailing : .leading)
    }

    private var liveBubble: some View {
        let isMine = conversation.liveLanguage.map { $0 == conversation.myLanguage } ?? false
        return HStack {
            if isMine { Spacer(minLength: 48) }
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(conversation.liveText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(isMine ? .trailing : .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemBackground).opacity(0.7))
            )
            if !isMine { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if conversation.turns.isEmpty && conversation.liveText.isEmpty {
            return
        }
        withAnimation(.easeOut(duration: 0.2)) {
            if !conversation.liveText.isEmpty {
                proxy.scrollTo("live", anchor: .bottom)
            } else if let last = conversation.turns.last?.id {
                proxy.scrollTo(last, anchor: .bottom)
            }
        }
    }

    // MARK: - 底部控制

    private var controlBar: some View {
        VStack(spacing: 10) {
            if let error = conversation.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }

            if conversation.status == .preparing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在准备…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            Button {
                if conversation.isListening {
                    Task { await conversation.stop() }
                } else {
                    Task { await conversation.start() }
                }
            } label: {
                Image(systemName: conversation.isListening ? "stop.fill" : "mic.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(
                        Circle()
                            .fill(
                                conversation.isListening
                                    ? AnyShapeStyle(Color.red)
                                    : AnyShapeStyle(
                                        LinearGradient(colors: [Palette.teal, Palette.indigo],
                                                       startPoint: .topLeading,
                                                       endPoint: .bottomTrailing)
                                    )
                            )
                    )
                    .shadow(color: (conversation.isListening ? Color.red : Palette.teal).opacity(0.35),
                            radius: 14, x: 0, y: 6)
            }
            .disabled(conversation.status == .preparing)
            .opacity(conversation.status == .preparing ? 0.5 : 1)
            .accessibilityLabel(conversation.isListening ? "结束对话" : "开始对话")

            Text(conversation.isListening
                 ? "聆听中 · \(conversation.myLanguage.displayName)进右耳、\(conversation.otherLanguage.displayName)进左耳"
                 : "开始后自动识别双方语言并互译")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

#Preview {
    ConversationView(conversation: ConversationController(), onBack: {})
}
