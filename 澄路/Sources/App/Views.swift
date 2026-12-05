import SwiftUI
import Charts
import UniformTypeIdentifiers

// 显式使用稳定的 State 属性包装器，兼容仅安装 Command Line Tools 的构建环境。
typealias LocalState<Value> = SwiftUI.State<Value>

enum Page: String, CaseIterable, Identifiable {
    case overview = "概览"
    case nodes = "线路"
    case profiles = "配置"
    case diagnostics = "安全检查"
    case accounts = "我的账号"
    case managedNetwork = "自营网络"
    case coverage = "Claude 保障"
    case business = "业务中心"
    case activity = "活动记录"
    case help = "帮助"
    case settings = "设置"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .nodes: return "arrow.triangle.branch"
        case .profiles: return "square.stack.3d.up"
        case .diagnostics: return "checkmark.shield"
        case .accounts: return "person.badge.key"
        case .managedNetwork: return "point.3.connected.trianglepath.dotted"
        case .coverage: return "umbrella"
        case .business: return "building.columns"
        case .activity: return "clock.arrow.circlepath"
        case .help: return "book.closed"
        case .settings: return "slider.horizontal.3"
        }
    }

    static let protectionGroup: [Page] = [.overview, .nodes, .profiles, .diagnostics]
    static let serviceGroup: [Page] = [.accounts, .managedNetwork, .coverage, .business]
    static let systemGroup: [Page] = [.activity, .help, .settings]
}

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var notices = BusinessNotifications.shared
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var businessRuntime = BusinessRuntime.shared

    @LocalState private var page: Page = .overview
    @LocalState private var showImport = false
    @LocalState private var showOnboarding = false
    @LocalState private var timezone = TimeZone.current.identifier
    @LocalState private var diagnosticFilter = "all"
    @LocalState private var settingsCategory = "all"

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                header
                Divider().opacity(0.6)
                if page == .business {
                    BusinessCenterView(section: model.businessSection)
                        .environmentObject(model)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            priorityBanner
                            switch page {
                            case .overview:
                                overview
                            case .nodes:
                                nodes
                            case .profiles:
                                profiles
                            case .diagnostics:
                                diagnostics
                            case .accounts:
                                WebsiteAccountsView(
                                    canOpenPlatform: PreparationPolicy.connection(model.guardStatus, reachable: model.guardStatusReadable, now: Date()) == .ready,
                                    guardStatus: model.guardStatus,
                                    guardStatusReadable: model.guardStatusReadable,
                                    dependencies: .live,
                                    embedded: true
                                )
                            case .managedNetwork:
                                ManagedNetworkView(dependencies: .live, embedded: true)
                            case .coverage:
                                ClaudeCoverageView(model: model.coverage, embedded: true)
                            case .business:
                                EmptyView()
                            case .activity:
                                activity
                            case .help:
                                HelpView().environmentObject(model)
                            case .settings:
                                settings
                            }
                        }
                        .padding(.horizontal, 30)
                        .padding(.vertical, 26)
                        .frame(maxWidth: 1120, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .background(Style.background)
        }
        .onChange(of: model.businessNavigationID) { _, _ in
            if model.businessSection == "network" {
                page = .managedNetwork
            } else {
                page = .business
            }
        }
        .frame(minWidth: 1000, minHeight: 680)
        .tint(Style.accent)
        .sheet(isPresented: $showImport) { ImportView().environmentObject(model) }
        .sheet(item: $model.requestedScreeningProfile) { profile in
            NodeScreeningView(profile: profile).environmentObject(model)
        }
        .sheet(isPresented: $showOnboarding) {
            FirstUseView { destination in
                model.preferences.onboardingDismissed = true
                model.save()
                showOnboarding = false
                if let destination { page = destination }
            }
            .environmentObject(model)
        }
        .task {
            if model.businessSection == "network" {
                page = .managedNetwork
            } else if model.businessSection != "account" {
                page = .business
            }
            if (model.preferences.onboardingDismissed ?? model.preferences.onboardingComplete) != true && model.profiles.isEmpty && !model.hasActiveSession {
                showOnboarding = true
            }
        }
        .alert("操作未完成", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("知道了", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(item: $model.networkRiskAction) { action in
            NetworkRiskConfirmation(action: action).environmentObject(model)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Style.accent)
                        .frame(width: 34, height: 34)
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("澄路")
                            .font(.system(size: 19, weight: .bold))
                        Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知版本")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Style.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Style.accent.opacity(0.12), in: Capsule())
                    }
                    Text("固定出口与系统级防泄漏")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 18)
            .padding(.horizontal, 18)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    sidebarGroup("网络与防护", items: Page.protectionGroup)
                    sidebarGroup("账号与专线", items: Page.serviceGroup)
                    sidebarGroup("服务与系统", items: Page.systemGroup)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            Spacer(minLength: 8)

            // 底部实时防护微舱
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        page = .overview
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(sidebarStatusColor)
                                    .frame(width: 8, height: 8)
                                Text(sidebarStatusTitle)
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                if model.systemProtectionConnected, let since = model.guardStatus.since {
                                    Text(DurationFormat.elapsed(from: since, to: clock.date))
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(sidebarStatusSubtitle)
                                .font(.system(size: 11, design: model.exitIP != "尚未检测" && model.phase.isConnected ? .monospaced : .default))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Style.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Style.separator, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    HStack {
                        Button("恢复网络") {
                            model.networkRiskAction = .recover
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .buttonStyle(.link)
                        .disabled(model.phase.isBusy || model.working)

                        Spacer()

                        Button("准备向导") {
                            showOnboarding = true
                        }
                        .font(.system(size: 11.5))
                        .buttonStyle(.link)
                    }
                    .padding(.horizontal, 4)
                }
                .padding(14)
            }
        }
        .frame(width: 224)
        .background(.regularMaterial)
    }

    private func sidebarGroup(_ title: String, items: [Page]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)

            ForEach(items) { item in
                let active = page == item
                Button {
                    page = item
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 14, weight: active ? .semibold : .regular))
                            .frame(width: 20)
                        Text(item.rawValue)
                            .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                        Spacer(minLength: 4)
                        sidebarBadge(for: item)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                    .contentShape(Rectangle())
                    .background(active ? Style.accent.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .foregroundStyle(active ? Style.accent : Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func sidebarBadge(for item: Page) -> some View {
        switch item {
        case .profiles:
            if let profile = model.selectedProfile, !model.profileScreeningSummary(profile).ready {
                Circle().fill(Style.caution).frame(width: 6, height: 6)
            } else if !model.profiles.isEmpty {
                Text("\(model.profiles.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        case .diagnostics:
            let issues = model.diagnostics.filter { $0.verdict == .fail || $0.verdict == .warning }.count
            if issues > 0 {
                Text("\(issues)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Style.caution)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Style.caution.opacity(0.14), in: Capsule())
            }
        case .coverage:
            if !model.coverage.tracking.isEmpty {
                Circle().fill(Style.accent).frame(width: 7, height: 7)
            }
        case .business:
            if let unread = notices.unreadMessages, unread > 0 {
                Text("\(unread)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Style.accent, in: Capsule())
            }
        default:
            EmptyView()
        }
    }

    private var sidebarStatusColor: Color {
        if let conflicts = model.guardStatus.networkConflicts, !conflicts.isEmpty { return Style.danger }
        if model.guardStatus.phase == "paused" || model.preactivationActive { return Style.caution }
        if model.phase.isConnected { return Style.accent }
        if case .failed = model.phase { return Style.danger }
        return .secondary
    }

    private var sidebarStatusTitle: String {
        if let conflicts = model.guardStatus.networkConflicts, !conflicts.isEmpty { return "检测到网络冲突" }
        if model.preactivationActive { return "开通前阻断中" }
        if model.guardStatus.phase == "paused" { return "防护临时暂停" }
        if model.phase.isConnected { return "全机防护运行中" }
        if model.phase.isBusy { return "正在切换状态…" }
        return "尚未建立连接"
    }

    private var sidebarStatusSubtitle: String {
        if model.phase.isConnected && model.exitIP != "尚未检测" && !model.exitIP.isEmpty {
            return "出口 " + model.exitIP
        }
        if let profile = model.selectedProfile {
            return profile.name
        }
        return "点击添加或选择出口配置"
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Text(page.rawValue)
                .font(.system(size: 16, weight: .semibold))

            Button {
                showOnboarding = true
            } label: {
                Label("准备清单", systemImage: "checklist")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            if model.importBusy || model.working || model.phase.isBusy || model.screeningBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(model.screeningBusy ? "节点探测中" : "正在处理")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            if model.phase.isConnected {
                HStack(spacing: 8) {
                    Text("↓ \(Formatters.rate(model.downloadRate))")
                    Text("↑ \(Formatters.rate(model.uploadRate))")
                }
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Style.surfaceMuted, in: Capsule())
            }

            StatusPill(
                text: model.fullProtection ? "全机 TUN 防护" : model.systemApplied ? "系统代理" : "本地固定代理",
                icon: model.fullProtection ? "shield.lefthalf.filled" : "link",
                tone: model.phase.isConnected ? .accent : .neutral
            )

            if model.phase.isConnected {
                StatusPill(text: "已受保护", icon: "checkmark.circle.fill", tone: .accent)
            } else if model.guardStatus.phase == "paused" {
                StatusPill(text: "已暂停", icon: "pause.circle.fill", tone: .caution)
            } else if model.preactivationActive {
                StatusPill(text: "公网阻断中", icon: "hand.raised.fill", tone: .caution)
            }
        }
        .padding(.horizontal, 26)
        .frame(height: 56)
        .background(Style.surface.opacity(0.6))
    }

    // MARK: - Priority Alert Banner

    @ViewBuilder
    private var priorityBanner: some View {
        if let conflicts = model.guardStatus.networkConflicts, !conflicts.isEmpty {
            bannerBox(
                icon: "exclamationmark.octagon.fill",
                tone: .danger,
                title: "发现冲突的 VPN / 代理环境，已阻止敏感操作",
                detail: "检测到：\(conflicts.joined(separator: "、"))。请先在对应软件中正常断开，或清理失效的本机残留代理。"
            ) {
                Button("清理残留代理") {
                    Task { await model.cleanStaleProxy(undo: false) }
                }
                .controlSize(.small)
                .disabled(model.working || model.guardBusy || model.phase.isConnected)

                Button("查看检查") { page = .diagnostics }
                    .controlSize(.small)
            }
        } else if model.needsRecovery && !model.phase.isConnected {
            bannerBox(
                icon: "exclamationmark.triangle.fill",
                tone: .caution,
                title: "检测到上次遗留的系统网络快照",
                detail: "请先还原上次接管前的 DNS 与代理设置，再发起新的受保护连接。"
            ) {
                Button("恢复网络") { model.networkRiskAction = .recover }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.phase.isBusy || model.working)
            }
        } else if !model.localStorageNotice.isEmpty {
            bannerBox(
                icon: "externaldrive.badge.exclamationmark",
                tone: .caution,
                title: "本地数据目录需要检查",
                detail: model.localStorageNotice
            ) {
                Button("打开数据文件夹") { NSWorkspace.shared.open(Paths.root) }
                    .controlSize(.small)
            }
        } else if updater.receipt?.phase == "prepared", let next = updater.receipt?.next {
            bannerBox(
                icon: "arrow.down.circle.fill",
                tone: .accent,
                title: "新版本 \(next.version)（构建 \(next.build)）已验证就绪",
                detail: "更新包签名核验已通过。断开连接并卸载网络后台后即可一键替换安装。"
            ) {
                Button("前往更新") {
                    settingsCategory = "process"
                    page = .settings
                }
                .controlSize(.small)
            }
        } else if page == .overview, let profile = model.selectedProfile, !model.phase.isConnected {
            let summary = model.profileScreeningSummary(profile)
            if !summary.ready {
                bannerBox(
                    icon: "waveform.and.magnifyingglass",
                    tone: .caution,
                    title: "当前配置“\(profile.name)”尚未完成出口筛选锁定",
                    detail: summary.detail + "（筛选通过后才能开启系统级固定出口连接）。"
                ) {
                    Button("立即检测筛选") {
                        model.requestedScreeningProfile = profile
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private func bannerBox<Actions: View>(icon: String, tone: Tone, title: String, detail: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(tone.foreground)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                actions()
            }
        }
        .padding(14)
        .background(tone.background, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(tone.foreground.opacity(0.26), lineWidth: 1))
    }

    // MARK: - Overview (Hero Instrument Console + Workspace)

    private var overview: some View {
        VStack(alignment: .leading, spacing: 20) {
            heroConsole

            // 三列实时遥测数据卡
            HStack(alignment: .top, spacing: 14) {
                telemetryCard(
                    title: "实时下行速率",
                    icon: "arrow.down.circle",
                    value: Formatters.rate(model.downloadRate),
                    subtitle: "本次会话累计下载 " + Formatters.bytes(model.downloadTotal)
                )
                telemetryCard(
                    title: "实时上行速率",
                    icon: "arrow.up.circle",
                    value: Formatters.rate(model.uploadRate),
                    subtitle: "本次会话累计上传 " + Formatters.bytes(model.uploadTotal)
                )
                usageSummaryCard
            }

            // 1 分钟实时流量曲线
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("最近 1 分钟吞吐趋势", systemImage: "waveform.path.ecg")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        if let peak = model.history.max(), peak > 0 {
                            Text("峰值 " + Formatters.rate(peak))
                                .font(.system(size: 11.5, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } else {
                            Text("下行速率采样")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.history.isEmpty {
                        ZStack {
                            Path { p in
                                p.move(to: CGPoint(x: 0, y: 52))
                                p.addLine(to: CGPoint(x: 960, y: 52))
                            }
                            .stroke(Style.separator, style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                            Text("建立连接后实时绘制每秒真实流量曲线")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .frame(height: 98)
                        .clipped()
                    } else {
                        Chart(Array(model.history.enumerated()), id: \.offset) { item in
                            AreaMark(x: .value("采样", item.offset), y: .value("下载速率", item.element))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [Style.accent.opacity(0.24), Style.accent.opacity(0.02)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            LineMark(x: .value("采样", item.offset), y: .value("下载速率", item.element))
                                .foregroundStyle(Style.accent)
                                .lineStyle(StrokeStyle(lineWidth: 2))
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis(.hidden)
                        .chartYScale(domain: 0...max(1024, (model.history.max() ?? 0) * 1.15))
                        .frame(height: 98)
                        .accessibilityLabel("最近一分钟下载速率")
                    }
                }
            }

            // 底部双栏：核心功能快捷工作台 + 最近动态
            HStack(alignment: .top, spacing: 16) {
                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("核心功能直达")
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Text("点击直接进入对应工作台")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            quickActionTile(
                                icon: "waveform.and.magnifyingglass",
                                title: "节点检测与筛选",
                                subtitle: model.selectedProfile.map { model.profileScreeningSummary($0).badge } ?? "导入订阅并锁定出口"
                            ) {
                                if let profile = model.selectedProfile {
                                    model.requestedScreeningProfile = profile
                                } else {
                                    showImport = true
                                }
                            }

                            quickActionTile(
                                icon: "person.badge.key",
                                title: "我的 Claude 账号",
                                subtitle: "一键免密邮件登录与团队邀请"
                            ) {
                                page = .accounts
                            }

                            quickActionTile(
                                icon: "point.3.connected.trianglepath.dotted",
                                title: "自营网络与分段探测",
                                subtitle: "入口→出口→Claude 三跳监控"
                            ) {
                                page = .managedNetwork
                            }

                            quickActionTile(
                                icon: "umbrella",
                                title: "Claude 保障与体检",
                                subtitle: !model.coverage.tracking.isEmpty ? "正在持续采样留存" : "采样登记与浏览器 WebRTC 实测"
                            ) {
                                page = .coverage
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                SurfaceCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("最近连接动态")
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Button("全部记录") { page = .activity }
                                .buttonStyle(.link)
                                .font(.system(size: 12))
                        }

                        if model.events.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("暂无本机连接事件")
                                    .font(.system(size: 13, weight: .medium))
                                Text("配置导入、防护启停、切线与安全检查结果会按时间记录在此，不记录任何浏览内容。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 18)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(model.events.prefix(4)) { event in
                                    HStack(alignment: .top, spacing: 10) {
                                        Text(event.date.formatted(date: .omitted, time: .shortened))
                                            .font(.system(size: 11, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .frame(width: 48, alignment: .leading)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(event.title)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .lineLimit(1)
                                            if !event.detail.isEmpty {
                                                Text(event.detail)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(width: 350)
            }
        }
    }

    private var heroConsole: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            VStack(alignment: .leading, spacing: 20) {
                // 上层：主状态与控制开关
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(heroIndicatorColor)
                                .frame(width: 10, height: 10)
                            Text(model.connectionTitle)
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.white)
                            if model.systemProtectionConnected, let since = model.guardStatus.since {
                                Text("已守护 " + DurationFormat.elapsed(from: since, to: clock.date))
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(Color(red: 0.56, green: 0.94, blue: 0.87))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(Color.white.opacity(0.11), in: Capsule())
                            }
                        }

                        Text(model.statusDetail)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 540, alignment: .leading)

                        if model.guardStatus.phase == "paused", let until = model.guardStatus.pauseUntil {
                            Label(
                                (model.guardStatus.mode == "wifi-login" ? "认证 Wi-Fi 临时放行中 · 最迟于 " : "防护暂停中（Claude 域名仍受控） · 将于 ")
                                    + until.formatted(date: .omitted, time: .shortened) + " 自动恢复",
                                systemImage: "timer"
                            )
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(red: 0.98, green: 0.78, blue: 0.42))
                        }
                    }

                    Spacer(minLength: 0)

                    VStack(alignment: .trailing, spacing: 10) {
                        mainButton
                        HStack(spacing: 10) {
                            if model.phase.isConnected {
                                Menu {
                                    ForEach([10, 30, 60], id: \.self) { n in
                                        Button("暂停 \(n) 分钟…") { model.requestedPauseMinutes = n }
                                    }
                                } label: {
                                    Label("暂停防护", systemImage: "pause.circle")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.white.opacity(0.88))
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                            if model.systemProtectionActive && !model.preactivationActive && model.guardStatus.phase != "paused" {
                                Button {
                                    model.networkRiskAction = .wifiLogin
                                } label: {
                                    Label("认证 Wi-Fi", systemImage: "wifi.exclamationmark")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.white.opacity(0.88))
                                }
                                .buttonStyle(.plain)
                                .disabled(model.guardBusy || model.phase.isBusy)
                            }
                            Button {
                                page = .diagnostics
                                Task { await model.diagnose() }
                            } label: {
                                Label("安全体检", systemImage: "checkmark.shield")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color(red: 0.56, green: 0.94, blue: 0.87))
                            }
                            .buttonStyle(.plain)
                            .disabled(model.working)
                        }
                    }
                }

                // 中层：四跳拓扑仪
                HStack(spacing: 8) {
                    topologyNode(
                        icon: "laptopcomputer",
                        label: "这台 Mac",
                        value: Host.current().localizedName ?? "本机终端",
                        sub: model.guardStatus.physicalInterface.map { "物理接口 \($0)" } ?? "本地网络",
                        active: true
                    )
                    topologyConnector(active: model.systemProtectionActive || model.phase.isConnected)
                    topologyNode(
                        icon: "shield.lefthalf.filled",
                        label: "系统接管层",
                        value: model.systemProtectionActive ? (model.guardStatus.tunnel ?? "PF + TUN") : (model.fullProtection ? "待启动特权防护" : "本地固定代理"),
                        sub: model.preactivationActive ? "仅允许局域网" : (model.guardStatus.firewallLoaded ? "故障自动阻断已挂载" : "连接时自动装载规则"),
                        active: model.systemProtectionActive || model.phase.isConnected
                    )
                    topologyConnector(active: model.phase.isConnected)
                    topologyNode(
                        icon: "arrow.triangle.branch",
                        label: "固定出口线路",
                        value: model.actualNode.isEmpty ? (model.selectedProfile?.name ?? "尚未选择配置") : model.actualNode.replacingOccurrences(of: "节点 / ", with: ""),
                        sub: model.guardStatus.endpointCount > 0 ? "同出口池 \(model.guardStatus.endpointCount) 条通过线路" : (model.selectedProfile?.source ?? "等待导入订阅或节点"),
                        active: model.phase.isConnected
                    )
                    topologyConnector(active: model.phase.isConnected && model.exitIP != "尚未检测")
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "globe.asia.australia.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color(red: 0.56, green: 0.94, blue: 0.87))
                            Text("公网出口 IPv4")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.68))
                        }
                        CopyableMonoValue(
                            value: model.exitIP.isEmpty ? "—" : model.exitIP,
                            fontSize: 14.5,
                            lightOnDark: true
                        )
                        Text(model.currentExitTimezone.map { "时区 \($0)" } ?? (model.phase.isConnected ? "点击 IP 可复制" : "连接后锁定会话 IP"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .lineLimit(1)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Style.consoleCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Style.consoleBorder, lineWidth: 1))
                }

                // 下层：四项防护支柱指示条
                HStack(spacing: 18) {
                    pillarItem("PF 防火墙规则", active: model.guardStatus.firewallLoaded)
                    pillarItem("受控加密 DNS", active: model.guardStatus.dnsApplied)
                    pillarItem("系统 IPv6 阻断", active: model.guardStatus.ipv6Blocked)
                    pillarItem("浏览器 WebRTC 策略", active: BrowserProtection.evidence().configured)
                    Spacer()
                    if let profile = model.selectedProfile {
                        Button {
                            page = .profiles
                        } label: {
                            Text("配置：" + profile.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.78))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            showImport = true
                        } label: {
                            Text("+ 导入首份配置")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color(red: 0.56, green: 0.94, blue: 0.87))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
            .padding(24)
            .background(Style.consoleBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 1))
        }
    }

    private var heroIndicatorColor: Color {
        if let conflicts = model.guardStatus.networkConflicts, !conflicts.isEmpty { return Color(red: 0.98, green: 0.42, blue: 0.38) }
        if model.guardStatus.phase == "paused" || model.preactivationActive { return Color(red: 0.98, green: 0.76, blue: 0.35) }
        if model.phase.isConnected { return Color(red: 0.45, green: 0.95, blue: 0.84) }
        return Color.white.opacity(0.45)
    }

    private func topologyNode(icon: String, label: String, value: String, sub: String, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(active ? Color(red: 0.56, green: 0.94, blue: 0.87) : Color.white.opacity(0.45))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.68))
            }
            Text(value)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(sub)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.58))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Style.consoleCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(active ? Color(red: 0.48, green: 0.90, blue: 0.82).opacity(0.32) : Style.consoleBorder, lineWidth: 1))
    }

    private func topologyConnector(active: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(active ? Color(red: 0.56, green: 0.94, blue: 0.87) : Color.white.opacity(0.25))
    }

    private func pillarItem(_ title: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 11.5))
                .foregroundStyle(active ? Color(red: 0.48, green: 0.92, blue: 0.84) : Color.white.opacity(0.42))
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(active ? Color.white.opacity(0.92) : Color.white.opacity(0.55))
        }
    }

    @ViewBuilder
    private var mainButton: some View {
        if model.preactivationActive {
            if model.selectedProfile != nil {
                Button {
                    Task { await model.connect() }
                } label: {
                    Label(model.connectionActionTitle, systemImage: model.canConnect ? "power" : "waveform.and.magnifyingglass")
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canRequestConnection)
            } else {
                Button {
                    showImport = true
                } label: {
                    Label("添加出口配置", systemImage: "plus")
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        } else if model.systemProtectionActive && !model.systemProtectionConnected {
            Button {
                Task { await model.guardAction("resume") }
            } label: {
                Label("重试当前出口", systemImage: "arrow.clockwise")
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.guardBusy || model.phase.isBusy)
        } else if model.guardStatus.phase == "paused" {
            Button {
                Task { await model.guardAction("resume") }
            } label: {
                Label("恢复完整防护", systemImage: "play.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.guardBusy)
        } else if model.phase.isConnected {
            Button {
                model.networkRiskAction = .disconnect
            } label: {
                Label("断开连接", systemImage: "power")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.white.opacity(0.24), lineWidth: 1))
            }
            .buttonStyle(.plain)
        } else if model.needsRecovery || model.hasActiveSession {
            Button {
                model.networkRiskAction = .recover
            } label: {
                Label("恢复网络", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.phase.isBusy || model.working)
        } else if model.profiles.isEmpty {
            Button {
                showImport = true
            } label: {
                Label("添加配置", systemImage: "plus")
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        } else if let profile = model.selectedProfile, !model.profileScreeningSummary(profile).ready {
            Button {
                model.requestedScreeningProfile = profile
            } label: {
                Label("检测并锁定出口", systemImage: "waveform.and.magnifyingglass")
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canRequestConnection)
        } else {
            Button {
                Task { await model.connect() }
            } label: {
                Label(model.phase.isBusy ? "正在连接…" : model.connectionActionTitle, systemImage: "power")
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canConnect)
        }
    }

    private func telemetryCard(title: String, icon: String, value: String, subtitle: String) -> some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 25, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var usageSummaryCard: some View {
        SurfaceCard(padding: 18) {
            if let usage = model.guardStatus.usage {
                VStack(alignment: .leading, spacing: 8) {
                    Label("本月设备采样 · \(usage.period) UTC", systemImage: "chart.bar.xaxis")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(Formatters.bytes(usage.upload + usage.download))
                        .font(.system(size: 25, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                    Text(model.guardStatus.usageSyncFailed == true ? "最近补报待重试 · 待同步 \(usage.pending) 条" : "待同步队列 \(usage.pending) 条" + (usage.undated > 0 ? " · 旧记录 \(usage.undated) 条" : ""))
                        .font(.system(size: 11.5))
                        .foregroundStyle(model.guardStatus.usageSyncFailed == true ? Style.caution : .secondary)
                        .lineLimit(1)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("防护覆盖范围", systemImage: "lock.shield")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(model.fullProtection ? "全局固定出口" : "本地代理端口")
                        .font(.system(size: 22, weight: .semibold))
                    Text(model.fullProtection ? "全机 IPv4 接管 + 系统阻止 IPv6 绕行" : "127.0.0.1:\(model.preferences.mixedPort)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func quickActionTile(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Style.accent)
                    .frame(width: 34, height: 34)
                    .background(Style.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Style.surfaceMuted.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Nodes & Speed Test

    private var nodes: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionHeading("线路与同出口调度", subtitle: "默认固定线路，故障时阻断并提示；仅手动开启自动优选后，才会在同一已锁定出口 IP 内换线。") {
                Button {
                    Task { await model.testNodes() }
                } label: {
                    Label(model.testingNodes ? "正在探测延迟…" : "刷新全部延迟", systemImage: "waveform.path.ecg")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.phase.isConnected || model.testingNodes)
            }

            // 多出口快捷切换栏
            if !model.profiles.isEmpty {
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("已保存的出口配置（\(model.profiles.count)/5）")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Button("管理与筛选配置") { page = .profiles }
                                .buttonStyle(.link)
                                .font(.system(size: 12))
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(model.profiles) { profile in
                                    let isCurrent = profile.id == model.preferences.selectedProfileID
                                    let summary = model.profileScreeningSummary(profile)
                                    Button {
                                        if summary.ready {
                                            Task { await model.switchProtectedProfile(profile) }
                                        } else {
                                            model.requestedScreeningProfile = profile
                                        }
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(isCurrent ? Style.accent : .secondary)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(profile.name)
                                                    .font(.system(size: 12.5, weight: .semibold))
                                                Text(summary.badge)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(summary.tone.foreground)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(isCurrent ? Style.accent.opacity(0.11) : Style.surfaceMuted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(isCurrent ? Style.accent : Style.separator, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(model.guardBusy || model.phase.isBusy || model.importBusy)
                                }
                            }
                        }
                    }
                }
            }

            // 测速与差线路反馈卡片
            SurfaceCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("吞吐测速与线路反馈")
                                .font(.system(size: 14, weight: .semibold))
                            Text(model.speedDetail)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment:.trailing,spacing:5) {
                            Text(model.speedLabel(node:model.actualNode,direction:.download))
                            Text(model.speedLabel(node:model.actualNode,direction:.upload))
                        }.font(.system(size:12,design:.monospaced)).foregroundStyle(.secondary)

                    }

                    HStack(spacing: 10) {
                        Button {
                            model.startSpeedMeasurement()
                        } label: {
                            Label(model.speedBusy ? "测速中…" : "5 MB 下载测速", systemImage: "speedometer")
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.speedContext == nil || model.speedBusy)

                        Button("5 MB 上传测速") {model.startSpeedMeasurement(direction:.upload)}
                            .buttonStyle(.bordered).disabled(model.speedContext == nil || model.speedBusy)

                        if model.speedBusy {
                            Button("取消测速") { model.cancelSpeedMeasurement() }
                        }

                        Button {
                            Task { await model.reportPoorLine() }
                        } label: {
                            Label(model.feedbackBusy ? "正在上报…" : "这条线路不好用", systemImage: "exclamationmark.bubble")
                        }
                        .disabled(!model.phase.isConnected || model.testingNodes || model.feedbackBusy)

                        Button("重试同步反馈") {
                            Task { await model.retryLineFeedback() }
                        }
                        .font(.system(size: 12))
                        .buttonStyle(.link)
                        .disabled(model.feedbackBusy)
                    }

                    Text("每次经当前线路传输 5 MB Cloudflare 测试样本，上限 20 秒。上传仅使用生成的测试数据。测速或反馈不会替你换线；切换后需重新测速，历史结果保留供比较。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            if let profile=model.selectedProfile {SubscriptionLinesView(profile:profile)}

            if !model.canSelectLine {
                emptyState(
                    "连接后查看与切换固定线路",
                    detail: "激活后可直接连接自己的订阅。请先在概览页连接，之后可分别测速并手动选择固定线路。",
                    symbol: "arrow.triangle.branch"
                ) {
                    Button("前往概览连接") { page = .overview }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                if model.guardStatus.phase=="blocked" {Text(model.selectedNode==ConfigFactory.automatic ? "当前出口池不可用，系统保持阻断。可改为固定线路后手动重试。" : "固定线路当前不可用。可手动选择下方其他已准入线路；系统不会自行切换。").foregroundStyle(Style.caution)}
                // 模式双卡选择
                HStack(spacing: 12) {
                    if model.fullProtection && model.selectedProfile?.managedExitID != nil { modeChoiceCard(
                        selected: model.selectedNode == ConfigFactory.automatic,
                        icon: "sparkles",
                        title: "自动优选（可选）",
                        subtitle: "当前实际承载：" + (model.actualNode.isEmpty ? "自动选择中" : model.actualNode.replacingOccurrences(of: "节点 / ", with: ""))
                    ) {
                        Task { await model.selectNode(ConfigFactory.automatic) }
                    }}

                    modeChoiceCard(
                        selected: model.selectedNode != ConfigFactory.automatic,
                        icon: "pin.fill",
                        title: "固定线路（默认）",
                        subtitle: model.selectedNode == ConfigFactory.automatic ? "在下方列表点选任意线路即可固定" : "已固定：" + model.selectedNode.replacingOccurrences(of: "节点 / ", with: "")
                    ) {
                        if model.selectedNode == ConfigFactory.automatic, model.nodes.contains(where:{$0.name==model.actualNode}) {
                            Task { await model.selectNode(model.actualNode) }
                        }
                    }
                }

                SurfaceCard(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.nodes.enumerated()), id: \.element.id) { index, node in
                            let isSelected = model.selectedNode == node.name
                            let isActual = model.actualNode == node.name
                            Button {
                                Task { await model.selectNode(node.name) }
                            } label: {
                                HStack(spacing: 14) {
                                    SignalBars(delay: node.delay, alive: node.alive)
                                        .frame(width: 24)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 8) {
                                            Text(node.name.replacingOccurrences(of: "节点 / ", with: ""))
                                                .font(.system(size: 13.5, weight: isSelected || isActual ? .semibold : .medium))
                                            if isActual {
                                                StatusPill(text: "当前承载", tone: .accent)
                                            }
                                        }
                                        Text(model.speedLabel(node:node.name,direction:.download)).font(.system(size:11)).foregroundStyle(.secondary)
                                        Text(model.speedLabel(node:node.name,direction:.upload)).font(.system(size:11)).foregroundStyle(.secondary)
                                        Text(node.type.uppercased())
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Text(node.delay.map { "\($0) ms" } ?? (node.alive ? "待测速" : "不可达"))
                                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(!node.alive ? Style.danger : (node.delay ?? 0) > 300 ? Style.caution : .secondary)

                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 15))
                                        .foregroundStyle(isSelected ? Style.accent : Color.secondary.opacity(0.35))
                                }
                                .padding(.vertical, 13)
                                .padding(.horizontal, 18)
                                .background(isSelected ? Style.accent.opacity(0.06) : Color.clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if index < model.nodes.count - 1 {
                                Divider().padding(.leading, 56)
                            }
                        }
                    }
                }
            }
        }
        .disabled(model.lineSwitchBusy)
    }

    private func modeChoiceCard(selected: Bool, icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? Style.accent : .secondary)
                    .frame(width: 36, height: 36)
                    .background((selected ? Style.accent : Color.primary).opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Style.accent : .secondary)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Style.accent.opacity(0.08) : Style.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? Style.accent : Style.separator, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Profiles

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionHeading("出口配置与节点筛选", subtitle: "每个账户最多保存 5 份出口配置。自带订阅地址加密保存在 macOS 钥匙串，客户端激活后可直接连接自带订阅并固定线路；站点与信誉体检可单独执行。") {
                HStack(spacing: 10) {
                    if businessRuntime.ready {
                        Button {
                            Task { await model.syncBusinessConfiguration() }
                        } label: {
                            Label("同步后台托管出口", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(!model.businessSyncAllowed)
                    }
                    Button {
                        showImport = true
                    } label: {
                        Label("添加配置", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.phase.isConnected || model.phase.isBusy || model.importBusy)
                }
            }

            if model.profiles.isEmpty {
                emptyState(
                    "还没有任何出口配置",
                    detail: "支持导入 HTTPS 订阅链接、Clash / Mihomo YAML 配置文件，或 SS / VMess / VLESS / Trojan / Hysteria2 / SOCKS5 节点链接。",
                    symbol: "square.stack.3d.up"
                ) {
                    Button("添加第一份配置") { showImport = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                VStack(spacing: 12) {
                    ForEach(model.profiles) { profile in
                        ProfileRow(profile: profile) {
                            model.requestedScreeningProfile = profile
                        }
                        .environmentObject(model)
                    }
                }
            }

            if model.phase.isConnected {
                Label("系统防护开启期间可直接切换其他已筛选通过的配置；若需重新导入、更新订阅或删除配置，请先在概览页断开连接。", systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Diagnostics (35 Security Checks + Deep Capture + Browser Check)

    private var diagnostics: some View {
        let passCount = model.diagnostics.filter { $0.verdict == .pass }.count
        let warnCount = model.diagnostics.filter { $0.verdict == .warning }.count
        let failCount = model.diagnostics.filter { $0.verdict == .fail }.count
        let unknownCount = model.diagnostics.filter { $0.verdict == .unknown }.count
        let infoCount = model.diagnostics.filter { $0.verdict == .info }.count
        let executedCount = model.diagnostics.filter { $0.execution == .measured }.count
        let totalCount = max(1, model.diagnostics.count)

        return VStack(alignment: .leading, spacing: 20) {
            sectionHeading("安全检查与防泄漏实测", subtitle: "逐项核查 34 个检查项目。常规检查执行当前可用的系统与服务检查；需要连接、抓包、浏览器或测速的项目会显示条件和操作入口。") {
                HStack(spacing: 8) {
                    if !model.doctorReports.isEmpty {
                        Menu {
                            ForEach(model.doctorReports) { report in
                                Button("\(report.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(report.kind) · \(report.passed)项通过") {
                                    model.showDoctorReport(report.id)
                                }
                            }
                        } label: {
                            Label("历史报告 (\(model.doctorReports.count))", systemImage: "clock.arrow.circlepath")
                        }
                    }
                    if !model.diagnostics.isEmpty {
                        Button {
                            exportReport()
                        } label: {
                            Label("导出脱敏报告", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }

            // 三大检查引擎卡片并排呈现（彻底展现之前裸堆在角落的三大能力）
            HStack(alignment: .top, spacing: 14) {
                diagnosticEngineCard(
                    icon: "stethoscope",
                    title: "常规检查与条件核查（34 项）",
                    detail: "读取系统环境、防护组件、当前网络状态与业务服务；逐项报告结果或无法继续的具体原因。",
                    primaryTitle: model.working && model.deepCheckProgress.isEmpty ? "正在检查…" : "开始常规检查",
                    disabled: model.working || model.phase.isBusy
                ) {
                    Task { await model.diagnose() }
                } extra: {
                    EmptyView()
                }

                diagnosticEngineCard(
                    icon: "waveform.badge.magnifyingglass",
                    title: "一分钟深度检查",
                    detail: model.deepCheckProgress.isEmpty ? "绑定物理网卡执行直连/DNS/IPv6 绕行探针，并统计 60 秒 BPF 报文头。" : model.deepCheckProgress,
                    primaryTitle: !model.deepCheckProgress.isEmpty ? "物理接口观察中…" : "启动深度检查",
                    disabled: model.working || model.guardStatus.phase != "protected"
                ) {
                    Task { await model.deepSecurityCheck() }
                } extra: {
                    if model.guardStatus.phase != "protected" {
                        Text("需先开启完整系统防护")
                            .font(.system(size: 11))
                            .foregroundStyle(Style.caution)
                    }
                }

                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("独立浏览器实测（L10）", systemImage: "globe.badge.chevron.backward")
                            .font(.system(size: 14, weight: .semibold))
                        Text("打开真实浏览器一次性随机回环页，实测 HTTP 出口 IPv4、IPv6 与 WebRTC STUN 反射候选。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        HStack(spacing: 8) {
                            Button("默认浏览器实测") {
                                Task { await model.browserSecurityCheck() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.working || model.phase.isBusy)

                            Menu("指定浏览器") {
                                ForEach(BrowserProtection.browsers, id: \.bundleID) { browser in
                                    if NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) != nil {
                                        Button(browser.name) {
                                            Task { await model.browserSecurityCheck(bundleID: browser.bundleID) }
                                        }
                                    }
                                }
                                if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") != nil {
                                    Button("Safari") {
                                        Task { await model.browserSecurityCheck(bundleID: "com.apple.Safari") }
                                    }
                                }
                            }
                            .controlSize(.small)
                            .disabled(model.working || model.phase.isBusy)
                        }
                    }
                    .frame(minHeight: 126, alignment: .topLeading)
                }
            }

            if model.diagnostics.isEmpty {
                emptyState(
                    "尚无安全检查记录",
                    detail: "建议在开启系统防护后点击上方“开始常规检查”，再按需执行“一分钟深度检查”与“独立浏览器实测”。",
                    symbol: "checkmark.shield"
                ) {
                    Button("开始常规检查") { Task { await model.diagnose() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.working)
                }
            } else {
                // 报告比例汇总条与筛选器
                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            HStack(spacing: 16) {
                                summaryCounter(count: passCount, label: "通过", color: Style.accent)
                                summaryCounter(count: warnCount, label: "提醒", color: Style.caution)
                                summaryCounter(count: failCount, label: "异常", color: Style.danger)
                                summaryCounter(count: infoCount, label: "信息", color: .secondary)
                                summaryCounter(count: unknownCount, label: "待完成 / 待确认", color: .secondary)
                            }
                            Spacer()
                            if let id = model.currentReportID {
                                CopyableMonoValue(value: id, fontSize: 11.5)
                            }
                        }

                        if let report=model.doctorReports.first(where:{$0.id==model.currentReportID}) {
                            Text("\(report.kind) · \(report.startedAt.formatted()) · " + (model.diagnostics.contains{$0.execution != nil} ? "已执行 \(executedCount)/\(model.diagnostics.count) 项；其余项目的条件见各项说明。" : "此报告未记录分项执行状态，请重新检查或查看各项证据。"))
                                .font(.system(size:12)).foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            HStack(spacing: 2) {
                                if passCount > 0 {
                                    RoundedRectangle(cornerRadius: 3).fill(Style.accent)
                                        .frame(width: max(6, geo.size.width * CGFloat(passCount) / CGFloat(totalCount)))
                                }
                                if warnCount > 0 {
                                    RoundedRectangle(cornerRadius: 3).fill(Style.caution)
                                        .frame(width: max(6, geo.size.width * CGFloat(warnCount) / CGFloat(totalCount)))
                                }
                                if failCount > 0 {
                                    RoundedRectangle(cornerRadius: 3).fill(Style.danger)
                                        .frame(width: max(6, geo.size.width * CGFloat(failCount) / CGFloat(totalCount)))
                                }
                                if unknownCount + infoCount > 0 {
                                    RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.16))
                                        .frame(maxWidth: .infinity)
                                }
                            }
                        }
                        .frame(height: 7)

                        HStack {
                            Picker("筛选条目", selection: $diagnosticFilter) {
                                Text("全部 (\(model.diagnostics.count))").tag("all")
                                Text("需关注 (\(failCount + warnCount))").tag("issues")
                                Text("已通过 (\(passCount))").tag("pass")
                                Text("待完成 (\(unknownCount))").tag("unknown")
                                Text("信息 (\(infoCount))").tag("info")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 540)

                            Spacer()

                            DisclosureGroup("证据判读说明") {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(DiagnosticEvidencePolicy.scopeNotes, id: \.self) { note in
                                        Text("· " + note)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.top, 6)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: 360)
                        }
                    }
                }

                // 按分组结构化呈现所有检查项 + 就地修复快捷动作
                let groups = groupedDiagnostics
                VStack(spacing: 12) {
                    ForEach(groups, id: \.0) { groupName, items in
                        DiagnosticGroupSection(
                            groupName: groupName,
                            items: items,
                            onQuickFix: handleDiagnosticQuickFix
                        )
                    }
                }
            }
        }
    }

    private var groupedDiagnostics: [(String, [Diagnostic])] {
        let filtered = model.diagnostics.filter { item in
            switch diagnosticFilter {
            case "issues": return item.verdict == .fail || item.verdict == .warning
            case "pass": return item.verdict == .pass
            case "unknown": return item.verdict == .unknown
            case "info": return item.verdict == .info
            default: return true
            }
        }
        let order = ["环境", "防护", "真实 IP 检查", "深度检查", "浏览器", "一致性", "服务", "连接"]
        var dict = [String: [Diagnostic]]()
        for item in filtered {
            dict[item.group, default: []].append(item)
        }
        let known = order.compactMap { key -> (String, [Diagnostic])? in
            guard let list = dict[key], !list.isEmpty else { return nil }
            return (key, list)
        }
        let extras = dict.keys.filter { !order.contains($0) }.sorted().compactMap { key -> (String, [Diagnostic])? in
            guard let list = dict[key], !list.isEmpty else { return nil }
            return (key, list)
        }
        return known + extras
    }

    private func handleDiagnosticQuickFix(_ itemID: String) {
        switch itemID {
        case "E3":
            settingsCategory = "system"
            page = .settings
        case "E4":
            settingsCategory = "protection"
            page = .settings
        case "P7":
            model.configureBrowser("all")
        case "C1":
            settingsCategory = "system"
            page = .settings
        case "S4":
            page = .nodes
        case "L10", "L5", "L6":
            Task { await model.browserSecurityCheck() }
        case "L2", "L3", "L7", "L9", "P5":
            if model.guardStatus.phase=="protected" {Task {await model.deepSecurityCheck()}}
            else{page = .overview}
        case "S1", "S6", "E9":
            model.businessSection="account";page = .business
        case "S2", "S3":
            page = .profiles
        default:
            page = .settings
        }
    }

    private func diagnosticEngineCard<Extra: View>(
        icon: String,
        title: String,
        detail: String,
        primaryTitle: String,
        disabled: Bool,
        action: @escaping () -> Void,
        @ViewBuilder extra: () -> Extra
    ) -> some View {
        SurfaceCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    Button(primaryTitle, action: action)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(disabled)
                    extra()
                }
            }
            .frame(minHeight: 126, alignment: .topLeading)
        }
    }

    private func summaryCounter(count: Int, label: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text("\(count)")
                .font(.system(size: 18, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func exportReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "澄路-连接诊断.txt"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try model.exportDiagnostics().write(to: url, atomically: true, encoding: .utf8)
            } catch {
                model.errorMessage = "导出失败，请选择可写入的位置。"
            }
        }
    }

    // MARK: - Activity

    private var activity: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionHeading("本机活动记录", subtitle: "仅保留本机最近 100 条状态切换、节点筛选与诊断操作摘要，绝不记录访问域名或传输内容。") {
                Button("清空记录") { model.clearHistory() }
                    .disabled(model.events.isEmpty)
            }

            if model.events.isEmpty {
                emptyState(
                    "暂无本机连接足迹",
                    detail: "导入配置、开启防护、切换线路或执行安全检查后，时间线会在此处清晰呈现。",
                    symbol: "clock.arrow.circlepath"
                ) { EmptyView() }
            } else {
                SurfaceCard(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.events.enumerated()), id: \.element.id) { index, event in
                            HStack(alignment: .top, spacing: 18) {
                                Text(event.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 136, alignment: .leading)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(event.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    if !event.detail.isEmpty {
                                        Text(event.detail)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.vertical, 13)
                            .padding(.horizontal, 18)

                            if index < model.events.count - 1 {
                                Divider().padding(.leading, 18)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Settings (Categorized Cards)

    private var settings: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionHeading("系统与防护设置", subtitle: "按模块管理全机接管策略、时间时区一致性、Claude 进程优雅守护、签名更新与应急网络恢复。") {
                Button("保存连接偏好") { model.save() }
                    .buttonStyle(.borderedProminent)
            }

            Picker("设置分组", selection: $settingsCategory) {
                Text("全部模块").tag("all")
                Text("防护与网络").tag("protection")
                Text("时间与浏览器").tag("system")
                Text("进程、后台与更新").tag("process")
                Text("恢复与卸载").tag("recovery")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Form {
                if settingsCategory == "all" || settingsCategory == "protection" {
                    Section("连接方式") {
                        Picker("连接方式",selection:$model.fullProtection) {
                            Text("全机 TUN 防护").tag(true)
                            Text("本地固定代理（保留现有代理）").tag(false)
                        }.disabled(model.hasActiveSession || model.phase.isBusy || model.guardBusy)
                        Text(model.fullProtection ? "连接时接管全机网络；存在其他代理隧道时不会强行接管。" : "仅提供 127.0.0.1:\(model.preferences.mixedPort) 的 HTTP / SOCKS 代理，不修改系统代理、DNS 或 TUN。需要在使用它的应用中指定该端口；此模式不提供全机防泄漏。")
                            .font(.system(size:12)).foregroundStyle(.secondary)
                    }
                    Section("开通前先断网（等待出口期间防直连泄漏）") {
                        Toggle("只允许局域网，等待出口开通", isOn: Binding(get: { model.preactivationActive }, set: { enabled in Task { await model.setPreactivation(enabled) } }))
                            .disabled(model.guardBusy || model.working || model.phase.isBusy || (model.hasActiveSession && !model.preactivationActive))
                        if !model.preactivationAuthorized {
                            Button("安装／更新开关授权") {Task{await model.preparePreactivation()}}
                                .disabled(model.guardBusy || model.hasActiveSession || model.working || model.importBusy || model.screeningBusy)
                                .help("仅安装并授权本版本的后台，不开启断网开关。")
                        }
                        if !model.preactivationProgress.isEmpty {
                            HStack(spacing:8) {
                                if model.guardBusy {ProgressView().controlSize(.small)}
                                Text(model.preactivationProgress).font(.system(size:12)).textSelection(.enabled)
                            }
                        }
                        Text("首次安装或更新防护后台需授权一次，此后本版本的日常开关无需重复输入密码。关闭窗口仍保持阻断；关闭此开关会恢复普通网络。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }

                    Section("全局出口与局域网规则") {
                        Label("全局公网出口 · IPv4 锁定 + 系统阻止 IPv6 绕行", systemImage: "shield.fill")
                            .foregroundStyle(Style.accent)
                        Toggle("允许局域网直接访问（打印机、路由器与 NAS）", isOn: $model.preferences.allowLAN)
                        TextField("预期出口 IPv4（可选锁定）", text: Binding(get: { model.guardOptions.expectedExitIPv4 ?? "" }, set: { model.guardOptions.expectedExitIPv4 = $0.isEmpty ? nil : $0 }))
                        TextField("额外私有局域网直连 CIDR（逗号分隔）", text: Binding(get: { model.guardOptions.exceptions.joined(separator: ",") }, set: { model.guardOptions.exceptions = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
                        TextField("HTTP / SOCKS 混合端口", value: $model.preferences.mixedPort, format: .number.grouping(.never))
                        TextField("本机控制端口", value: $model.preferences.controllerPort, format: .number.grouping(.never))
                        Text("连接期间以上参数锁定；首次连通后锁定会话 IPv4，不允许添加公网直连例外。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .disabled(model.hasActiveSession || model.phase.isBusy)

                    Section("残留系统代理修复") {
                        Text("仅在没有活动 VPN / 冲突进程，且本机遗留代理端口明确拒绝连接时安全清理；2 分钟内支持一键撤销。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("一键关闭残留系统代理") { Task { await model.cleanStaleProxy(undo: false) } }
                            Button("撤销清理（2 分钟内）") { Task { await model.cleanStaleProxy(undo: true) } }
                        }
                        .disabled(model.working || model.guardBusy || model.phase.isConnected)
                    }
                }

                if settingsCategory == "all" || settingsCategory == "system" {
                    Section("外观、菜单栏与通知") {
                        Picker("界面颜色模式", selection: $model.preferences.appearance) {
                            Text("跟随系统").tag("system")
                            Text("浅色").tag("light")
                            Text("深色").tag("dark")
                        }
                        Toggle("菜单栏实时显示上下行网速", isOn: Binding(get: { model.preferences.menuBarShowsSpeed ?? true }, set: { model.preferences.menuBarShowsSpeed = $0; model.save() }))
                        Toggle("登录后自动启动澄路主界面", isOn: Binding(get: { model.loginLaunchEnabled }, set: { model.setLoginLaunch($0) }))
                        Toggle("系统防护、工单回复与授权到期通知", isOn: Binding(get: { model.preferences.notifications }, set: { enabled in Task { await model.setNotifications(enabled) } }))
                        BusinessNotificationSettings()
                    }

                    Section("时区一致性对照") {
                        Text(model.timezoneDetail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        if let zone = model.currentExitTimezone {
                            Button("一键将系统时区对齐为出口时区：" + zone) {
                                timezone = zone
                                Task { await model.guardAction("timezone", extra: ["zone": zone]) }
                            }
                            .disabled(model.guardBusy)
                        }
                        TextField("目标系统时区标识", text: $timezone)
                        HStack {
                            Button("应用指定时区") { Task { await model.guardAction("timezone", extra: ["zone": timezone]) } }
                            Button("恢复更改前的原时区") { Task { await model.guardAction("timezone-restore") } }
                        }
                        .disabled(model.guardBusy)
                    }

                    Section("可信 HTTPS 系统时间校准") {
                        ClockSettings().environmentObject(model)
                    }

                    Section("浏览器 WebRTC 防泄漏策略") {
                        Button("生成并安装 Chrome / Edge / Brave / Firefox 保护描述文件") { model.configureBrowser("all") }
                        Button("打开系统设置查看或移除浏览器策略") { model.openBrowserPolicySettings() }
                        Text("限制浏览器 WebRTC 非代理 UDP 探测；需在系统设置“描述文件”中确认安装并重启浏览器。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                if settingsCategory == "all" || settingsCategory == "process" {
                    Section("Claude / Claude Code 后台进程管理") {
                        ProcessSettings().environmentObject(model)
                    }

                    Section("客户端签名更新") {
                        UpdateSettings().environmentObject(model)
                    }

                    Section("本机业务与特权防护后台") {
                        BusinessServiceSettings().environmentObject(model)
                        Divider()
                        Button("卸载网络防护后台（保留本机账户与配置）") {
                            Task { await model.uninstallGuard() }
                        }
                        .disabled(model.hasActiveSession || model.guardBusy || model.working)
                    }
                }

                if settingsCategory == "all" || settingsCategory == "recovery" {
                    Section("危险操作与应急网络恢复") {
                        LabeledContent("本机数据目录") {
                            Button("在访达中打开") { NSWorkspace.shared.open(Paths.root) }
                        }
                        LabeledContent("接管前网络快照") {
                            Button("恢复接管前的网络设置") { model.networkRiskAction = .recover }
                                .disabled(model.phase.isBusy || model.working)
                        }
                        Button("启动独立网络恢复工具（澄路网络恢复.app）") {
                            NSWorkspace.shared.open(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("澄路网络恢复.app"))
                        }
                        Button("打开完整卸载工具（澄路卸载.app）", role: .destructive) {
                            let configuration = NSWorkspace.OpenConfiguration()
                            configuration.arguments = ["--target", Bundle.main.bundleURL.path]
                            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("澄路卸载.app"), configuration: configuration) { _, error in
                                if let error { Task { @MainActor in model.errorMessage = error.localizedDescription } }
                            }
                        }
                        .disabled(model.working || model.guardBusy || model.phase.isBusy)

                        Button("彻底退出并恢复普通网络（暴露真实 IP）", role: .destructive) {
                            model.networkRiskAction = .quit
                        }
                        .disabled(model.guardBusy || model.working || model.phase.isBusy)

                        Text("恢复操作仅撤回澄路写入的 DNS、代理、时区与独立 PF 锚点规则，绝不破坏其他软件设置。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    Section("关于澄路") {
                        LabeledContent("客户端版本", value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0") + "（构建 " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知") + "） · 本机开发验证版")
                        Text("连接内核：" + model.engineVersion)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Link("Mihomo 开源内核与许可说明", destination: URL(string: "https://github.com/MetaCubeX/mihomo/tree/Meta")!)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 560)
        }
    }

    // MARK: - Shared Helpers

    private func sectionHeading<Content: View>(_ title: String, subtitle: String, @ViewBuilder action: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            action()
        }
    }

    private func emptyState<Content: View>(_ title: String, detail: String, symbol: String, @ViewBuilder action: () -> Content) -> some View {
        SurfaceCard(padding: 42) {
            VStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Style.accent)
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                action()
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Diagnostic Group Section

struct DiagnosticGroupSection: View {
    let groupName: String
    let items: [Diagnostic]
    let onQuickFix: (String) -> Void
    @LocalState private var isExpanded: Bool = true
    @LocalState private var expandedIDs: Set<String> = []

    private var issueCount: Int {
        items.filter { $0.verdict == .fail || $0.verdict == .warning }.count
    }

    private var passCount: Int {
        items.filter { $0.verdict == .pass }.count
    }

    var body: some View {
        SurfaceCard(padding: 0) {
            VStack(spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text(groupName)
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("共 \(items.count) 项")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if issueCount > 0 {
                            StatusPill(text: "\(issueCount) 项需关注", icon: "exclamationmark.circle.fill", tone: .caution)
                        } else if passCount == items.count {
                            StatusPill(text: "全部通过", icon: "checkmark.circle.fill", tone: .accent)
                        } else {
                            StatusPill(text: "\(passCount) 项通过", tone: .neutral)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    Divider()
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            let detailOpen = expandedIDs.contains(item.id)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: verdictSymbol(item.verdict))
                                        .foregroundStyle(verdictColor(item.verdict))
                                        .font(.system(size: 15))
                                        .frame(width: 20)
                                        .padding(.top, 2)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text(item.id)
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(Style.surfaceMuted, in: RoundedRectangle(cornerRadius: 4))
                                            Text(item.title)
                                                .font(.system(size: 13.5, weight: .semibold))
                                        }
                                        Text(item.detail)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }

                                    Spacer(minLength: 12)

                                    HStack(spacing: 8) {
                                        if let fixTitle = quickFixTitle(for: item) {
                                            Button(fixTitle) {
                                                onQuickFix(item.id)
                                            }
                                            .controlSize(.small)
                                        }

                                        Button {
                                            if detailOpen { expandedIDs.remove(item.id) } else { expandedIDs.insert(item.id) }
                                        } label: {
                                            StatusPill(text: item.statusTitle, tone: verdictTone(item.verdict))
                                        }
                                        .buttonStyle(.plain)
                                        .help("点击展开或收起检测方法与证据范围")
                                    }
                                }

                                if detailOpen {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text("检测方法：" + item.method)
                                        if !item.evidence.isEmpty {
                                            Text("采样证据：" + item.evidence.joined(separator: " ； "))
                                        }
                                        if !item.limitations.isEmpty {
                                            Text("范围边界：" + item.limitations)
                                        }
                                    }
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Style.surfaceMuted.opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .padding(.leading, 32)
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 13)

                            if idx < items.count - 1 {
                                Divider().padding(.leading, 50)
                            }
                        }
                    }
                }
            }
        }
    }

    private func quickFixTitle(for item: Diagnostic) -> String? {
        guard item.verdict != .pass else { return nil }
        switch item.id {
        case "E3": return "校准时间"
        case "E4": return "处理冲突"
        case "P7": return "配置保护"
        case "C1": return "时区设置"
        case "S4": return "前往测速"
        case "L5", "L6": return "浏览器实测"
        case "L2", "L3", "L7", "L9", "P5": return "连接 / 深度检查"
        case "S1", "S6", "E9": return "业务中心"
        case "S2", "S3": return "检查配置"
        default: return nil
        }
    }

    private func verdictSymbol(_ value: Diagnostic.Verdict) -> String {
        switch value {
        case .pass: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .unknown: return "minus.circle"
        case .fail: return "xmark.octagon.fill"
        case .info: return "info.circle"
        }
    }

    private func verdictColor(_ value: Diagnostic.Verdict) -> Color {
        switch value {
        case .pass: return Style.accent
        case .warning: return Style.caution
        case .unknown, .info: return .secondary
        case .fail: return Style.danger
        }
    }

    private func verdictTone(_ value: Diagnostic.Verdict) -> Tone {
        switch value {
        case .pass: return .accent
        case .warning: return .caution
        case .fail: return .danger
        case .unknown, .info: return .neutral
        }
    }
}

// MARK: - Profile Row & Import Sheet

struct ProfileRow: View {
    @EnvironmentObject var model: AppModel
    let profile: Profile
    var onOpenScreening: () -> Void
    @LocalState private var confirmDelete = false

    private var isSelected: Bool {
        profile.id == model.preferences.selectedProfileID
    }

    var body: some View {
        let summary = model.profileScreeningSummary(profile)
        let actionDisabled = (model.phase.isConnected && !model.systemProtectionActive) || model.phase.isBusy || model.importBusy || model.guardBusy

        SurfaceCard(padding: 18, borderTone: isSelected ? Style.accent.opacity(0.45) : Style.separator) {
            HStack(spacing: 16) {
                Image(systemName: profile.managedExitID != nil ? "checkmark.seal.fill" : (profile.isSubscription ? "link" : "doc.text"))
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Style.accent)
                    .frame(width: 44, height: 44)
                    .background(Style.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(profile.name)
                            .font(.system(size: 15, weight: .semibold))
                        if isSelected {
                            StatusPill(text: "当前选中", icon: "checkmark", tone: .accent)
                        }
                        StatusPill(text: summary.badge, tone: summary.tone)
                    }
                    Text("\(profile.source) · 更新于 \(profile.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(summary.detail)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                if model.importBusy { ProgressView().controlSize(.small) }

                HStack(spacing: 8) {
                    Button {
                        onOpenScreening()
                    } label: {
                        Label("检测与筛选", systemImage: "waveform.and.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(actionDisabled)

                    if !isSelected {
                        Button("使用配置") {
                            Task { await model.switchProtectedProfile(profile) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(actionDisabled)
                    }

                    Menu {
                        Button("检测与筛选节点") { onOpenScreening() }
                        Button("使用这份配置") { Task { await model.switchProtectedProfile(profile) } }
                        if profile.isSubscription {
                            Button("更新订阅") { Task { await model.updateProfile(profile) } }
                        }
                        Divider()
                        Button("删除配置", role: .destructive) { confirmDelete = true }
                            .disabled(model.configurationLocked)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16))
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 30)
                    .disabled(actionDisabled)
                    .accessibilityLabel("管理 \(profile.name)")
                }
            }
        }
        .confirmationDialog("删除“\(profile.name)”？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除配置", role: .destructive) { model.deleteProfile(profile) }
        } message: {
            Text("同时删除本机配置、筛选记录和钥匙串中的订阅地址。")
        }
    }
}

struct ImportView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @LocalState private var name = ""
    @LocalState private var text = ""
    @LocalState private var kind = 0
    @LocalState private var inlineError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("导入你的出口配置")
                        .font(.system(size: 23, weight: .semibold))
                    Text("导入后请点击“检测与筛选”锁定单个公网 IPv4 出口组。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭导入")
                .disabled(model.importBusy)
            }

            Picker("导入方式", selection: $kind) {
                Text("HTTPS 订阅地址").tag(0)
                Text("节点链接 / 配置文件").tag(1)
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 7) {
                Text("配置名称")
                    .font(.system(size: 12.5, weight: .medium))
                TextField("例如：美西固定独享出口", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            if kind == 0 {
                VStack(alignment: .leading, spacing: 7) {
                    Text("HTTPS 订阅链接")
                        .font(.system(size: 12.5, weight: .medium))
                    SecureField("https://…", text: $text)
                        .textFieldStyle(.roundedBorder)
                    Label("订阅凭据仅加密写入 macOS 系统钥匙串，不会明文出现在日志或磁盘配置中。", systemImage: "key.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("分享链接或 Clash / Mihomo 配置内容")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Button("从文件读取…") { chooseFile() }
                            .controlSize(.small)
                    }
                    TextEditor(text: $text)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 180)
                        .padding(6)
                        .background(Style.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Style.separator))
                    Text("支持 SS、VMess、VLESS、Trojan、Hysteria2、SOCKS5 链接，或含 proxies 字段的 YAML / JSON。仅提取节点参数，忽略外部脚本与分流规则。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            if let inlineError {
                Label(inlineError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Style.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if model.importBusy {
                    ProgressView().controlSize(.small)
                    Text("正在拉取并通过内核语法校验…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .disabled(model.importBusy)
                Button("校验并保存") {
                    Task {
                        inlineError = nil
                        if await model.addProfile(name: name, text: text, subscription: kind == 0) {
                            dismiss()
                        } else {
                            inlineError = model.errorMessage
                            model.errorMessage = nil
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.importBusy)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 590)
        .background(Style.background)
        .tint(Style.accent)
        .interactiveDismissDisabled(model.importBusy)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.yaml, .json, .plainText, .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                guard (attrs[.size] as? NSNumber)?.intValue ?? 0 <= ProfileImporter.maximumBytes else {
                    throw ChengluError.message("配置文件超过 4 MB。")
                }
                text = try String(contentsOf: url, encoding: .utf8)
                if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
            } catch {
                inlineError = "无法读取配置，请确认文件使用 UTF-8 编码且小于 4 MB。"
            }
        }
    }
}
