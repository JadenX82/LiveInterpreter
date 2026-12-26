import SwiftUI

/// 沉浸式浮窗设置页：显示原文 / 主题 / 字号，带实时预览。
struct PipSettingsView: View {
    @ObservedObject var pip: SubtitlePipController
    @Environment(\.dismiss) private var dismiss

    private let sampleSource = "This upgrade is a game changer for our workflow."
    private let sampleTranslation = "这次升级彻底改变了我们的工作方式。"

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PipPreview(appearance: pip.appearance, source: sampleSource, translation: sampleTranslation)
                        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
                        .listRowBackground(Color.clear)
                } header: {
                    Text("预览")
                }

                Section("显示") {
                    Toggle("显示原文", isOn: $pip.appearance.showSource)
                }

                Section("主题") {
                    Picker("浮窗主题", selection: $pip.appearance.theme) {
                        ForEach(PipTheme.allCases) { theme in
                            Text(theme.title).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("字号") {
                    Picker("译文字号", selection: $pip.appearance.fontSize) {
                        ForEach(PipFontSize.allCases) { size in
                            Text(size.title).tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Label {
                        Text("浮窗以系统画中画形式悬浮在其他 App 之上，可拖动位置、双指缩放、点关闭结束。")
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("沉浸式浮窗")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// 浮窗效果预览（与画中画实际渲染一致的配色与层级）。
private struct PipPreview: View {
    let appearance: PipAppearance
    let source: String
    let translation: String

    var body: some View {
        VStack(spacing: 8) {
            if appearance.showSource {
                Text(source)
                    .font(.system(size: sourceSize))
                    .foregroundStyle(secondaryColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            Text(translation)
                .font(.system(size: translationSize, weight: .semibold))
                .foregroundStyle(primaryColor)
                .multilineTextAlignment(.center)
                .lineLimit(3)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var backgroundColor: Color {
        appearance.theme == .dark ? Color.black.opacity(0.85) : Color.white.opacity(0.95)
    }

    private var primaryColor: Color {
        appearance.theme == .dark ? .white : Color(white: 0.08)
    }

    private var secondaryColor: Color {
        appearance.theme == .dark ? Color.white.opacity(0.62) : Color(white: 0.25).opacity(0.85)
    }

    private var translationSize: CGFloat {
        switch appearance.fontSize {
        case .small: return 17
        case .medium: return 20
        case .large: return 23
        }
    }

    private var sourceSize: CGFloat {
        translationSize * 0.58
    }
}
