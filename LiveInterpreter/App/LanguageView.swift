import SwiftUI
import Translation

/// 「语言包」页（设置 → 语言包）：各语言包状态、下载与删除。
/// 列表由 `SourceLanguage.allCases` 驱动，后续新增语言只需在枚举里加 case。
/// 用 ScrollView + 分组卡片（GroupedSection / GroupedRow）代替 List：
/// 自建推入转场里 List 首次布局会抽帧、内容闪一下才出现。
struct LanguageView: View {
    @ObservedObject var interpreter: Interpreter
    let onBack: () -> Void

    @State private var headerProgress: CGFloat = 0
    @State private var packStates: [SourceLanguage: PackState] = LanguageView.cachedStates
    @State private var preparingLanguage: SourceLanguage?
    @State private var prepareConfiguration: TranslationSession.Configuration?
    @State private var message: String?
    @State private var pendingDeletion: SourceLanguage?
    @State private var showDeleteDialog = false

    private enum PackState: Equatable {
        case checking
        case installed
        case available
        /// 用户已在 App 内删除（系统语言包由 iOS 统一管理，App 内按未下载处理）。
        case removed
        case unsupported
    }

    /// 上次查询到的语言包状态：再次进入页面时先用缓存渲染，
    /// 避免每一行都从「正在检查…」转圈闪成按钮，同时再做一次后台刷新。
    private static var cachedStates: [SourceLanguage: PackState] = [:]

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                GroupedSection(
                    header: "语言包",
                    footer: interpreter.isBusy
                        ? "同传进行中，暂停或结束后才能管理语言包。"
                        : "语言包为系统本机翻译模型，下载后可离线使用；已下载的可随时删除。源语言选「自动识别」时需同时安装英语、日语、韩语三个语言包。"
                ) {
                    let all = SourceLanguage.allCases
                    ForEach(all) { language in
                        GroupedRow(showsDivider: language != all.last) {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(language.pairTitle(direction: interpreter.direction))
                                        .font(.body.weight(.medium))
                                    Text(packDescription(for: language))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                packAccessory(for: language)
                            }
                        }
                    }
                }

                if let message {
                    GroupedSection {
                        GroupedRow(showsDivider: false) {
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                GroupedSection(footer: "后续版本会支持更多语言。") {
                    GroupedRow(showsDivider: false) {
                        HStack(spacing: 12) {
                            Label("更多语言包", systemImage: "plus.circle")
                            Spacer()
                            Text("后续版本")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            headerScrollProgress(for: geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, progress in
            headerProgress = progress
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageHeader(title: "语言包", onBack: onBack, backdrop: .grouped, scrollProgress: headerProgress)
        }
        .translationTask(prepareConfiguration) { session in
            guard let language = preparingLanguage else { return }
            let pair = language.pairTitle(direction: interpreter.direction)
            do {
                // 首次会弹出系统下载授权；已安装时立即返回。
                try await session.prepareTranslation()
                // 下载成功：清除「已删除」标记，恢复为已安装。
                LanguagePackStore.markInstalled(language)
                message = "\(pair) 语言包已就绪，可以开始同传。"
            } catch {
                message = "\(pair) 语言包准备失败：\(error.localizedDescription)"
            }
            preparingLanguage = nil
            prepareConfiguration = nil
            await refreshPackStates()
        }
        .confirmationDialog(
            "删除语言包",
            isPresented: $showDeleteDialog,
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { language in
            Button("删除", role: .destructive) {
                delete(language)
            }
            Button("取消", role: .cancel) {}
        } message: { language in
            Text("将删除「\(language.pairTitle(direction: interpreter.direction))」语言包，需要时可重新下载。")
        }
        .task {
            await refreshPackStates()
        }
    }

    // MARK: - 语言包

    private func packDescription(for language: SourceLanguage) -> String {
        switch packStates[language] ?? .checking {
        case .checking:
            return "正在检查…"
        case .installed:
            return "已安装，可离线翻译"
        case .available:
            return "尚未下载"
        case .removed:
            return "已删除，可重新下载"
        case .unsupported:
            return "当前系统不支持"
        }
    }

    @ViewBuilder
    private func packAccessory(for language: SourceLanguage) -> some View {
        if preparingLanguage == language {
            HStack(spacing: 6) {
                ProgressView()
                Text("准备中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            switch packStates[language] ?? .checking {
            case .checking:
                ProgressView()
            case .installed:
                Button("删除", role: .destructive) {
                    pendingDeletion = language
                    showDeleteDialog = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(interpreter.isBusy || preparingLanguage != nil)
            case .available, .removed:
                Button("下载") {
                    prepare(language)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(interpreter.isBusy || preparingLanguage != nil)
            case .unsupported:
                Text("不支持")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 操作

    @MainActor
    private func prepare(_ language: SourceLanguage) {
        guard !interpreter.isBusy, preparingLanguage == nil else { return }
        message = nil
        preparingLanguage = language
        let direction = interpreter.direction
        prepareConfiguration = TranslationSession.Configuration(
            source: language.resolvedTranslationSourceLanguage(direction: direction),
            target: language.resolvedTranslationTargetLanguage(direction: direction),
            preferredStrategy: .lowLatency
        )
    }

    private func delete(_ language: SourceLanguage) {
        guard !interpreter.isBusy, preparingLanguage == nil else { return }
        message = nil
        LanguagePackStore.markRemoved(language)
        packStates[language] = .removed
        message = "已删除「\(language.pairTitle(direction: interpreter.direction))」语言包，需要时可重新下载。"
        Task { await refreshPackStates() }
    }

    @MainActor
    private func refreshPackStates() async {
        let availability = LanguageAvailability()
        let direction = interpreter.direction
        var result: [SourceLanguage: PackState] = [:]
        for language in SourceLanguage.allCases {
            let status = await availability.status(
                from: language.resolvedTranslationSourceLanguage(direction: direction),
                to: language.resolvedTranslationTargetLanguage(direction: direction)
            )
            // 已删除的语言包在 App 内始终按「已删除」展示（系统不支持的情况除外）。
            if LanguagePackStore.isRemoved(language), status != .unsupported {
                result[language] = .removed
                continue
            }
            switch status {
            case .installed:
                result[language] = .installed
            case .supported:
                result[language] = .available
            case .unsupported:
                result[language] = .unsupported
            @unknown default:
                result[language] = .unsupported
            }
        }
        Self.cachedStates = result
        packStates = result
    }
}
