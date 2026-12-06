import SwiftUI
import AppKit

struct DiagnosticEntryCards:View {
    @EnvironmentObject var model:AppModel
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            if let active=model.activeDiagnostic {
                Label("正在进行："+active.title,systemImage:"clock").font(.headline)
                    .accessibilityIdentifier("diagnostic-active-kind")
                Text(active.location+" · "+active.scope).font(.callout).foregroundStyle(.secondary)
            }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],alignment:.leading,spacing:14) {
                diagnosticEngineCard(
                    icon: "stethoscope",
                    title: model.fullProtection ? "网络基础检查" : "当前连接检查",
                    detail: DiagnosticExperience.basic.location+"。"+DiagnosticExperience.basic.scope,
                    primaryTitle: model.activeDiagnostic == .basic ? "基础检查中…" : "检查本机设置",
                    disabled: model.diagnosticActionsDisabled
                ) {
                    Task { await model.diagnose() }
                } extra: {
                    EmptyView()
                }

                SurfaceCard(padding:16) {
                    VStack(alignment:.leading,spacing:10) {
                        Label("一分钟深度检查",systemImage:"waveform.badge.magnifyingglass").font(.headline)
                        Text(DiagnosticExperience.deep.location+"。"+DiagnosticExperience.deep.scope)
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer(minLength:4)
                        DeepDiagnosticButton().environmentObject(model)
                    }.frame(minHeight:126,alignment:.topLeading)
                }

                SurfaceCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("浏览器隐私检查", systemImage: "globe.badge.chevron.backward")
                            .font(.system(size: 14, weight: .semibold))
                        Text(DiagnosticExperience.browser.location+"。"+DiagnosticExperience.browser.scope)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        HStack(spacing: 8) {
                            Button(model.activeDiagnostic == .browser ? "浏览器检测中…" : "打开浏览器并实测") {
                                Task { await model.browserSecurityCheck() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.diagnosticActionsDisabled)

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
                            .disabled(model.diagnosticActionsDisabled)
                        }
                    }
                    .frame(minHeight: 126, alignment: .topLeading)
                }
                SurfaceCard(padding:16) {
                    VStack(alignment:.leading,spacing:10) {
                        Label(DiagnosticExperience.line.title,systemImage:"point.3.connected.trianglepath.dotted").font(.headline)
                        Text(DiagnosticExperience.line.location+"。"+DiagnosticExperience.line.scope).font(.callout).foregroundStyle(.secondary)
                        Text("仅在你选择网站验证时打开 Claude / ChatGPT 官网；不会打开浏览器隐私检测页。").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength:4)
                        Button("查看线路体检") {
                            if let profile=model.selectedProfile{model.requestedScreeningProfile=profile}else{model.navigateSetup(.configuration)}
                        }.buttonStyle(.bordered).disabled(model.diagnosticActionsDisabled)
                    }.frame(minHeight:126,alignment:.topLeading)
                }
            }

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

}
