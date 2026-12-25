import SwiftUI
import Translation

/// 「语言」Tab：源语言选择 + 各语言包状态与下载。
/// 列表由 `SourceLanguage.allCases` 驱动，后续新增语言只需在枚举里加 case。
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
                sourceSection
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
                do {
                    // 首次会弹出系统下载授权；已安装时立即返回。
                    try await session.prepareTranslation()
                    message = "\(language.pairTitle) 语言包已就绪，可以开始同传。"
                } catch {
                    message = "\(language.pairTitle) 语言包准备失败：\(error.localizedDescription)"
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
            .onChange(of: interpreter.autoDetectSource) { _, _ in
                message = nil
            }
        }
    }

    // MARK: - 源语言

    private var sourceSection: some View {
        Section {
            // 自动识别开关：开启后自动检测中 / 英 / 日 / 韩，关闭后用手动选择的语言。
            Toggle(isOn: $interpreter.autoDetectSource) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动识别")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("自动检测中、英、日、韩文")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(interpreter.isBusy)

            ForEach(SourceLanguage.allCases) { language in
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
                        if !interpreter.autoDetectSource && interpreter.sourceLanguage == language {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Palette.teal)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(interpreter.isBusy || interpreter.autoDetectSource)
                .opacity(opacity(for: language))
            }
        } header: {
            Text("源语言")
        } footer: {
            Text(sourceFooter)
        }
    }

    /// 语言项的显示透明度：自动识别开启或同传进行中时，未生效的项变灰。
    private func opacity(for language: SourceLanguage) -> Double {
        if interpreter.autoDetectSource { return 0.45 }
        if interpreter.isBusy && interpreter.sourceLanguage != language { return 0.45 }
        return 1
    }

    private var sourceFooter: String {
        if interpreter.isBusy {
            return "同传进行中，暂停或结束后才能切换源语言。"
        }
        if interpreter.autoDetectSource {
            return "已开启自动识别：自动检测中文、英语、日语、韩文，外语译成中文、中文直接显示。关闭后可手动指定单一源语言。"
        }
        return "选择要翻译的语音语言；译文固定为简体中文。"
    }

    // MARK: - 语言包

    private var packSection: some View {
        Section {
            ForEach(SourceLanguage.allCases) { language in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(language.pairTitle)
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

    private func prepare(_ language: SourceLanguage) {
        guard !interpreter.isBusy, preparingLanguage == nil else { return }
        message = nil
        preparingLanguage = language
        prepareConfiguration = TranslationSession.Configuration(
            source: language.translationLanguage,
            target: TranslationPair.target,
            preferredStrategy: .lowLatency
        )
    }

    @MainActor
    private func refreshPackStates() async {
        let availability = LanguageAvailability()
        var result: [SourceLanguage: PackState] = [:]
        for language in SourceLanguage.allCases {
            let status = await availability.status(from: language.translationLanguage, to: TranslationPair.target)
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
