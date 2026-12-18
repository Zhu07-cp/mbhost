import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var showFolderPicker = false
    @State private var showTechnical = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        header
                        statusCard
                        qqCard
                        if !model.extraApps.isEmpty {
                            extraAppsCard
                        }

                        if model.phase == .needsCarrier {
                            carrierCard
                        }

                        if let message = model.errorMessage {
                            errorCard(message)
                        }

                        if model.phase == .ready || model.switchLoaded || model.qq.loaded {
                            instructionsCard
                        }

                        if model.phase == .failed || model.errorMessage != nil {
                            technicalSection
                        }

                        footer
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                }
                .refreshable {
                    await model.bootstrap(force: true)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .fileImporter(
                isPresented: $showFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task { await model.selectCarrier(url) }
                }
            }
            .task {
                if model.phase == .checking && !model.busy {
                    await model.bootstrap()
                }
            }
        }
    }

    // MARK: - 顶部标题

    private var header: some View {
        HStack(spacing: 14) {
            Image("AppIconBrand")
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: Color.blue.opacity(0.22), radius: 9, y: 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(L("液态玻璃助手"))
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(L("一键开启微信、QQ 等液态玻璃界面"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                Task { await model.bootstrap(force: true) }
            } label: {
                Group {
                    if model.busy && model.phase != .ready {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
                .frame(width: 38, height: 38)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.06), lineWidth: 1))
            }
            .disabled(model.busy)
            .accessibilityLabel(L("重新检测"))
        }
        .padding(.top, 4)
    }

    // MARK: - 主开关卡片

    private var statusCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image("AppIconWeChat")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(L("微信"))
                        .font(.headline)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                        Text(statusText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                if model.phase == .checking || (model.phase == .ready && model.busy) {
                    ProgressView()
                        .frame(width: 52)
                } else {
                    Toggle("", isOn: Binding(
                        get: { model.switchOn },
                        set: { newValue in
                            Task { await model.setSwitch(newValue) }
                        }
                    ))
                    .labelsHidden()
                    .tint(Color.accentColor)
                    .scaleEffect(1.08)
                    .disabled(!model.canToggle)
                    .accessibilityLabel(L("微信液态玻璃开关"))
                }
            }

            if let notice = model.notice {
                Divider()
                    .padding(.vertical, 14)
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if model.exptDirectories.count > 1 && model.phase == .ready {
                Divider()
                    .padding(.vertical, 14)
                HStack(spacing: 10) {
                    Label(L("微信账号"), systemImage: "person.2")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(model.accounts) { account in
                            Button {
                                Task { await model.selectDirectory(account.directory) }
                            } label: {
                                if account.directory == model.selectedDirectory {
                                    Label(menuTitle(for: account), systemImage: "checkmark")
                                } else {
                                    Text(menuTitle(for: account))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(accountTitle)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                    .disabled(model.busy)
                }
                if let info = model.accountInfo(for: model.selectedDirectory),
                   !info.detail.isEmpty {
                    Text(info.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, 2)
                }
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    // MARK: - QQ 开关卡片

    private var qqCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image("AppIconQQ")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text("QQ")
                        .font(.headline)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(qqStatusColor)
                            .frame(width: 8, height: 8)
                        Text(model.qq.status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                if model.busy && !model.qq.loaded {
                    ProgressView()
                        .frame(width: 52)
                } else {
                    Toggle("", isOn: Binding(
                        get: { model.qq.on },
                        set: { newValue in
                            Task { await model.setQQSwitch(newValue) }
                        }
                    ))
                    .labelsHidden()
                    .tint(Color.accentColor)
                    .scaleEffect(1.08)
                    .disabled(!model.canToggleQQ)
                    .accessibilityLabel(L("QQ 液态玻璃开关"))
                }
            }

            if let notice = model.qq.notice {
                Divider()
                    .padding(.vertical, 14)
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let message = model.qq.errorMessage {
                Divider()
                    .padding(.vertical, 14)
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if model.qq.available && !model.qq.selectedAccount.isEmpty {
                Divider()
                    .padding(.vertical, 14)
                HStack(spacing: 10) {
                    Label(L("QQ 账号"), systemImage: "person.2")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if model.qq.accounts.count > 1 {
                        Menu {
                            ForEach(model.qq.accounts) { account in
                                Button {
                                    Task { await model.selectQQAccount(account.uin) }
                                } label: {
                                    if account.uin == model.qq.selectedAccount {
                                        Label(qqMenuTitle(for: account), systemImage: "checkmark")
                                    } else {
                                        Text(qqMenuTitle(for: account))
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(qqAccountTitle)
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                        .disabled(model.busy)
                    } else {
                        Text(qqAccountTitle)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                }
                if let info = model.qqAccountInfo(for: model.qq.selectedAccount),
                   !info.detail.isEmpty {
                    Text(info.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, 2)
                }
                Text(L("需使用标准模式与默认主题，仅底部导航栏生效"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    // MARK: - 更多应用卡片

    private var extraAppsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("更多应用"))
                    .font(.headline)
                Spacer()
                Text(L("切换前请先彻底退出对应应用"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 8)

            ForEach(Array(model.extraApps.enumerated()), id: \.element.id) { index, app in
                if index > 0 {
                    Divider()
                        .padding(.leading, 62)
                }
                extraAppRow(app)
            }
        }
        .padding(.bottom, 6)
        .background(cardBackground)
    }

    private func extraAppRow(_ app: ExtraAppInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Image(extraIconAsset(app.id))
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(extraStatusColor(app))
                            .frame(width: 7, height: 7)
                        Text(app.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Toggle("", isOn: Binding(
                    get: { app.enabled },
                    set: { newValue in
                        Task { await model.setExtraEnabled(app.id, newValue) }
                    }
                ))
                .labelsHidden()
                .tint(Color.accentColor)
                .scaleEffect(0.95)
                .disabled(!model.canToggleExtra(app))
                .accessibilityLabel(L("%@液态玻璃开关", app.name))
            }

            if let message = app.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.leading, 46)
            } else if let notice = app.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.green)
                    .padding(.leading, 46)
            } else if !app.available && !app.detail.isEmpty {
                Text(app.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 46)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    private func extraIconAsset(_ id: String) -> String {
        switch id {
        case "taobao": return "AppIconTaobao"
        case "twitter": return "AppIconX"
        case "weibo": return "AppIconWeibo"
        case "xhs": return "AppIconXHS"
        case "bili": return "AppIconBili"
        case "dp": return "AppIconDP"
        case "tiktok": return "AppIconTikTok"
        default: return "AppIconBrand"
        }
    }

    private func extraStatusColor(_ app: ExtraAppInfo) -> Color {
        if !app.available { return .gray }
        return app.enabled ? .green : .secondary
    }

    // MARK: - 选择访问文件夹

    private var carrierCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                Text(L("选择访问文件夹"))
                    .font(.headline)
            }

            Text(L("系统需要一次文件夹授权才能读取微信、QQ 等应用数据。请选择「我的 iPhone」或「iCloud 云盘」里的任意文件夹，建议新建一个空文件夹（例如「液态玻璃」）。该文件夹不会被读取或修改。"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                showFolderPicker = true
            } label: {
                Label(L("选择文件夹"), systemImage: "folder")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.busy)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.accentColor.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.22), lineWidth: 1)
                )
        )
    }

    // MARK: - 错误提示

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.phase != .needsCarrier {
                Button {
                    Task { await model.bootstrap(force: true) }
                } label: {
                    Label(L("重试"), systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .disabled(model.busy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.orange.opacity(0.22), lineWidth: 1)
                )
        )
    }

    // MARK: - 使用步骤

    private var instructionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("使用方法"))
                .font(.headline)

            stepRow(number: 1, title: L("彻底退出要修改的应用"), detail: L("上滑清除微信、QQ、淘宝、X、微博或小红书的后台，确保它没有在运行"))
            stepRow(number: 2, title: L("打开对应开关"), detail: L("工具会自动写入或还原对应应用的配置（多账号可分别切换）"))
            stepRow(number: 3, title: L("重新打开应用"), detail: L("微信/QQ/微博查看底栏，其他应用查看对应页面的液态玻璃效果"))

            Divider()

            Text(L("仅修改应用本地实验/灰度配置，不会修改安装包。QQ 需标准模式与默认主题；官方小红书需 iOS 27.1+（注入 XHSLiquid 插件则不限）；部分应用需保持最新版本并在退出后生效。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .background(cardBackground)
    }

    private func stepRow(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 技术详情（仅出错时显示，默认收起）

    private var technicalSection: some View {
        DisclosureGroup(isExpanded: $showTechnical) {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.diagnosticText)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    UIPasteboard.general.string = model.diagnosticText
                } label: {
                    Label(L("复制技术信息"), systemImage: "doc.on.doc")
                        .font(.footnote)
                }
            }
            .padding(.top, 6)
        } label: {
            Label(L("技术详情"), systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - 底部：署名

    private var footer: some View {
        VStack(spacing: 14) {
            VStack(spacing: 3) {
                Text("Copyright © 2026 zhosix")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(L("版本 %@", appVersion))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.top, 4)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    // MARK: - 样式辅助

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .shadow(color: Color.black.opacity(0.05), radius: 12, y: 5)
    }

    private var statusText: String {
        switch model.phase {
        case .checking:
            return L("正在检测…")
        case .needsCarrier:
            return L("需要选择访问文件夹")
        case .failed:
            return L("暂时不可用")
        case .ready:
            guard model.switchLoaded else { return L("正在读取…") }
            return model.switchOn ? L("已开启") : L("未开启")
        }
    }

    private var statusColor: Color {
        switch model.phase {
        case .checking:
            return .gray
        case .needsCarrier:
            return .orange
        case .failed:
            return .red
        case .ready:
            return model.switchOn ? .green : .secondary
        }
    }

    private var qqStatusColor: Color {
        if !model.qq.available {
            return .gray
        }
        return model.qq.on ? .green : .secondary
    }

    private var accountTitle: String {
        if let info = model.accountInfo(for: model.selectedDirectory) {
            return info.label
        }
        return L("选择账号")
    }

    private var qqAccountTitle: String {
        if let info = model.qqAccountInfo(for: model.qq.selectedAccount) {
            return info.label
        }
        return model.qq.selectedAccount
    }

    private func qqMenuTitle(for account: AppModel.QQAccount) -> String {
        if !account.nickname.isEmpty && account.nickname != account.uin {
            return "\(account.nickname)（\(account.uin)）"
        }
        return account.label
    }

    private func menuTitle(for account: AppModel.AccountInfo) -> String {
        if !account.nickname.isEmpty && !account.wechatId.isEmpty && account.nickname != account.wechatId {
            return "\(account.nickname)（\(account.wechatId)）"
        }
        return account.label
    }
}
