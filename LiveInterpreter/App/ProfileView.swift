import SwiftUI

/// 「设置」页：外观、语言包入口、检测更新、关于入口。
/// 用 ScrollView + 分组卡片（GroupedSection / GroupedRow）代替 List：
/// 自建推入转场里 List 首次布局会抽帧、内容闪一下才出现。
struct ProfileView: View {
    @ObservedObject var interpreter: Interpreter
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceKey.storageKey) private var appearanceRaw = AppTheme.light.rawValue

    @State private var headerProgress: CGFloat = 0
    @State private var isChecking = false
    @State private var availableUpdate: ReleaseInfo?
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var isAlertPresented = false
    @State private var route: ProfileRoute?

    /// 当前外观设置：设置页（sheet）同样按其立即变色，切换后无需重开。
    private var currentTheme: AppTheme {
        AppTheme(rawValue: appearanceRaw) ?? .light
    }

    var body: some View {
        PushNavigation(route: $route) {
            listContent
        } detail: { item in
            switch item {
            case .about:
                AboutView {
                    route = nil
                }
            case .language:
                LanguageView(interpreter: interpreter) {
                    route = nil
                }
            }
        }
        .preferredColorScheme(currentTheme.colorScheme)
        .onAppear {
            AppearanceApplier.apply(appearanceRaw)
        }
        .onChange(of: appearanceRaw) { _, newValue in
            AppearanceApplier.apply(newValue)
        }
    }

    private var listContent: some View {
        ScrollView {
            VStack(spacing: 22) {
                brandSection

                GroupedSection(
                    header: "外观",
                    footer: "浅色 / 深色可随时切换，跟随系统则与系统外观保持一致。"
                ) {
                    GroupedRow(showsDivider: false) {
                        Picker("外观模式", selection: $appearanceRaw) {
                            ForEach(AppTheme.allCases) { theme in
                                Text(theme.title).tag(theme.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                GroupedSection(
                    header: "语言",
                    footer: "管理离线翻译语言包的下载与删除。"
                ) {
                    GroupedRow(showsDivider: false) {
                        Button {
                            route = .language
                        } label: {
                            chevronRow("语言包", systemImage: "globe")
                        }
                        .buttonStyle(.plain)
                    }
                }

                GroupedSection(footer: "新版本发布在 GitHub Releases；检测到更新后可前往发布页查看说明并下载。") {
                    GroupedRow(showsDivider: false) {
                        Button {
                            Task { await checkForUpdates() }
                        } label: {
                            HStack(spacing: 12) {
                                Label("检测更新", systemImage: "arrow.triangle.2.circlepath")
                                Spacer()
                                if isChecking {
                                    ProgressView()
                                } else {
                                    chevron
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isChecking)
                    }
                }

                GroupedSection(header: "关于与帮助") {
                    GroupedRow(showsDivider: false) {
                        Button {
                            route = .about
                        } label: {
                            chevronRow("关于即听同传", systemImage: "info.circle")
                        }
                        .buttonStyle(.plain)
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
            SheetHeader(title: "设置", trailingTitle: "完成") {
                dismiss()
            }
            .scrollFadeHeaderBackground(.grouped, progress: headerProgress)
        }
        .sheet(item: $availableUpdate) { release in
            UpdateSheet(release: release)
        }
        .alert(alertTitle, isPresented: $isAlertPresented) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    // MARK: - 顶部品牌

    private var brandSection: some View {
        VStack(spacing: 10) {
            Image("BrandIcon")
                .resizable()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .shadow(color: Palette.indigo.opacity(0.22), radius: 10, x: 0, y: 5)

            Text("即听同传")
                .font(.title2.weight(.bold))
            Text(AppInfo.tagline)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(AppInfo.versionDisplay)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    // MARK: - 行样式

    private func chevronRow(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Label(title, systemImage: systemImage)
            Spacer()
            chevron
        }
        .contentShape(Rectangle())
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
    }

    @MainActor
    private func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        do {
            let latest = try await UpdateChecker.latestRelease()
            if UpdateChecker.isVersion(latest.tagName, newerThan: AppInfo.releaseVersion) {
                availableUpdate = latest
            } else {
                showAlert(
                    title: "已是最新版本",
                    message: "当前版本 \(AppInfo.versionDisplay) 已是最新。"
                )
            }
        } catch let error as UpdateCheckerError {
            showAlert(title: "检测更新失败", message: error.errorDescription ?? "请稍后再试。")
        } catch {
            showAlert(title: "检测更新失败", message: error.localizedDescription)
        }
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        isAlertPresented = true
    }
}

// MARK: - 新版本弹窗

private enum ProfileRoute: Hashable {
    case language
    case about
}

private struct UpdateSheet: View {
    let release: ReleaseInfo

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(Palette.teal)
                    .padding(.top, 26)

                Text("发现新版本")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Text("V\(release.displayVersion)")
                    .font(.system(size: 40, weight: .bold, design: .rounded))

                if let name = release.name, !name.isEmpty {
                    Text(name)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                Text("当前版本 V\(AppInfo.releaseVersion)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                if let url = release.pageURL {
                    Link(destination: url) {
                        Label("查看更新说明并下载", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.teal)
                    .padding(.horizontal, 24)
                }

                Button("稍后") {
                    dismiss()
                }
                .padding(.bottom, 16)
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }
}
