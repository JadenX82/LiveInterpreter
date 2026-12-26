import SwiftUI
import Translation

/// 「语言」Tab：翻译方向 + 外语选择 + 各语言包状态与下载。
struct LanguageView: View {
    @ObservedObject var interpreter: Interpreter

    @State private var packStates: [SourceLanguage: PackState] = [:]
    @State private var preparingLanguage: SourceLanguage?
    @State private var prepareConfiguration: TranslationSession.Configuration?
    @State private var message: String?

    private enum PackState: Equatable {
        case checking
        case installed
        case available
        case unsupported
    }

    var body: some View {
        NavigationStack {
            List {
                directionSection
                languageSection
                packSection
                if let message {
                    messageSection(message)
                }
                moreSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("语言")
            .navigationBarTitleDisplayMode(.inline)
            .translationTask(prepareConfiguration) { session in
                guard let language = preparingLanguage else { return }
                let title = pairTitle(for: language)
                do {
                    // 首次会弹出系统下载授权；已安装时立即返回。
                    try await session.prepareTranslation()
                    message = "\(title) 语言包已就绪，可以开始同传。"
                } catch {
                    message = "\(title) 语言包准备失败：\(error.localizedDescription)"
                }
                preparingLanguage = nil
                prepareConfiguration = nil
                await refreshPackStates()
            }
            .task {
                await refreshPackStates()
            }
            .onChange(of: interpreter.sourceLanguage) { _, _ in
                message = nil
            }
            .onChange(of: interpreter.direction) { _, _ in
                message = nil
                Task { await refreshPackStates() }
            }
        }
    }

    // MARK: - 翻译方向

    private var directionSection: some View {
        Section {
            Picker("翻译方向", selection: $interpreter.direction) {
                ForEach(TranslationDirection.allCases) { direction in
                    Text(direction.title).tag(direction)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("翻译方向")
        } footer: {
            Text(directionFooter)
        }
    }

    private var directionFooter: String {
        switch interpreter.direction {
        case .toChinese:
            return "外语 → 简体中文：听外语视频 / 播客，译文按句插进耳朵。"
        case .fromChinese:
            return "中文 → 外语：你说中文，译文用外语播报给外语朋友听。"
        }
    }

    // MARK: - 语言选择

    private var languageSection: some View {
        Section {
            ForEach(SourceLanguage.foreignLanguages) { language in
                Button {
                    select(language)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(language.displayName)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(language.nativeName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if interpreter.sourceLanguage == language {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Palette.teal)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(interpreter.isBusy)
                .opacity(opacity(for: language))
            }
        } header: {
            Text(languageSectionHeader)
        } footer: {
            Text(languageSectionFooter)
        }
    }

    private var languageSectionHeader: String {
        switch interpreter.direction {
        case .toChinese: return "源语言"
        case .fromChinese: return "目标语言"
        }
    }

    private var languageSectionFooter: String {
        if interpreter.isBusy {
            return "同传进行中，暂停或结束后才能切换语言。"
        }
        switch interpreter.direction {
        case .toChinese:
            return "选择要翻译的语音语言；译文固定为简体中文。"
        case .fromChinese:
            return "选择译文要播报的外语；源语言固定为中文。"
        }
    }

    /// 语言项的显示透明度：同传进行中时，未选中的项变灰。
    private func opacity(for language: SourceLanguage) -> Double {
        if interpreter.isBusy && interpreter.sourceLanguage != language { return 0.45 }
        return 1
    }

    // MARK: - 语言包

    private var packSection: some View {
        Section {
            ForEach(SourceLanguage.foreignLanguages) { language in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pairTitle(for: language))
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
                 ? "同传进行中，暂停或结束后才能准备语言包。"
                 : "翻译全部在本机完成；语言包只需下载一次，之后离线可用。首次识别某语言时，系统还会自动下载对应的语音模型。")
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
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                    .accessibilityLabel("已安装")
            case .available:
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
            Text("后续版本会加入更多国家的语言包；新增后会直接出现在上面的列表里，选择与下载方式不变。")
        }
    }

    // MARK: - 操作

    private func select(_ language: SourceLanguage) {
        guard !interpreter.isBusy, interpreter.sourceLanguage != language else { return }
        message = nil
        interpreter.sourceLanguage = language
    }

    /// 当前方向下，某个外语对应的翻译语言对（源，目标）。
    private func translationPair(for language: SourceLanguage) -> (source: SourceLanguage, target: SourceLanguage) {
        switch interpreter.direction {
        case .toChinese: return (language, .chinese)
        case .fromChinese: return (.chinese, language)
        }
    }

    /// 当前方向下，某个外语的语言对标题（如「英语 → 中文」/「中文 → 英语」）。
    private func pairTitle(for language: SourceLanguage) -> String {
        let pair = translationPair(for: language)
        return pair.source.pairTitle(to: pair.target)
    }

    private func prepare(_ language: SourceLanguage) {
        guard !interpreter.isBusy, preparingLanguage == nil else { return }
        message = nil
        preparingLanguage = language
        let pair = translationPair(for: language)
        prepareConfiguration = TranslationSession.Configuration(
            source: pair.source.translationLanguage,
            target: pair.target.translationLanguage,
            preferredStrategy: .lowLatency
        )
    }

    @MainActor
    private func refreshPackStates() async {
        let availability = LanguageAvailability()
        var result: [SourceLanguage: PackState] = [:]
        for language in SourceLanguage.foreignLanguages {
            let pair = translationPair(for: language)
            let status = await availability.status(
                from: pair.source.translationLanguage,
                to: pair.target.translationLanguage
            )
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
