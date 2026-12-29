import SwiftUI
import Translation

/// 「语言」Tab：各语言包状态、下载与删除。
/// 列表由 `SourceLanguage.allCases` 驱动，后续新增语言只需在枚举里加 case。
struct LanguageView: View {
    @ObservedObject var interpreter: Interpreter
    @Environment(\.dismiss) private var dismiss

    @State private var packStates: [SourceLanguage: PackState] = [:]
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
        /// Apple 不向第三方 App 提供该语言模型，使用 App 内置离线转换。
        case builtIn
        case unsupported
    }

    var body: some View {
        NavigationStack {
            List {
                packSection
                if let message {
                    messageSection(message)
                }
                moreSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("语言")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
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
    }

    // MARK: - 语言包

    private var packSection: some View {
        Section {
            ForEach(SourceLanguage.allCases) { language in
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
        } header: {
            Text("语言包")
        } footer: {
            Text(interpreter.isBusy
                 ? "同传进行中，暂停或结束后才能管理语言包。"
                 : "语言包为系统本机翻译模型，下载后可离线使用；已下载的可随时删除。粤语在系统未提供模型时使用 App 内置离线转换。")
        }
    }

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
        case .builtIn:
            return "使用 App 内置的离线粤语转换，无需下载"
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
            case .builtIn:
                Text("已内置")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .unsupported:
                Text("不支持")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func messageSection(_ text: String) -> some View {
        Section {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var moreSection: some View {
        Section {
            HStack(spacing: 12) {
                Label("更多语言包", systemImage: "plus.circle")
                Spacer()
                Text("后续版本")
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("后续版本会支持更多语言。")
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
        await TranslationLanguageCatalog.refresh()
        let availability = LanguageAvailability()
        let direction = interpreter.direction
        var result: [SourceLanguage: PackState] = [:]
        for language in SourceLanguage.allCases {
            // 粤语没有 Apple 模型时走 App 内置离线转换，直接按「已内置」展示。
            if TranslationLanguageCatalog.usesLocalFallback(for: language, direction: direction) {
                result[language] = .builtIn
                continue
            }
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
        packStates = result
    }
}
