import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case checking
        case ready
        case needsCarrier
        case failed
    }

    struct AccountInfo: Equatable, Identifiable {
        let directory: String
        let nickname: String
        let wechatId: String
        let label: String
        let detail: String

        var id: String { directory }
    }

    struct QQAccount: Equatable, Identifiable {
        let uin: String
        let nickname: String
        let label: String
        let detail: String

        var id: String { uin }
    }

    struct QQState: Equatable {
        var available = false
        var accounts: [QQAccount] = []
        var selectedAccount = ""
        var loaded = false
        var on = false
        var status = L("正在读取状态…")
        var notice: String?
        var errorMessage: String?
    }

    private struct QQPayload {
        let available: Bool
        let accounts: [QQAccount]
        let selectedAccount: String
        let enabled: Bool
        let detail: String
    }

    private enum BackendResult {
        case ok([String], [AccountInfo], String, QQPayload, [ExtraAppInfo])
        case failed(Int, String)
    }

    private enum OperationResult {
        case ok(String)
        case failed(String, String)
    }

    /// 第一次修改前记录下来的原始状态，用于「关」时精确还原。
    private struct ToggleRecord: Codable {
        var existed: Bool
        var exptId: String
        var itemBase64: String?
    }

    private static let directoryPrefKey = "liquidglasshelper.selectedDirectory"
    private static let qqAccountPrefKey = "liquidglasshelper.qq.selectedAccount"

    init() {
        Self.migrateLegacyPreferences()
    }

    /// 从旧版内部偏好键前缀迁移一次，保留容器缓存、载体书签与开关还原记录。
    private static func migrateLegacyPreferences() {
        let defaults = UserDefaults.standard
        let snapshot = defaults.dictionaryRepresentation()
        let prefixes = [("wcduoglass.", "liquidglasshelper."), ("WCDuoGlass.", "LiquidGlassHelper.")]
        for (oldPrefix, newPrefix) in prefixes {
            for key in snapshot.keys where key.hasPrefix(oldPrefix) {
                let newKey = newPrefix + key.dropFirst(oldPrefix.count)
                if defaults.object(forKey: newKey) == nil, let value = snapshot[key] {
                    defaults.set(value, forKey: newKey)
                }
                defaults.removeObject(forKey: key)
            }
        }
    }

    @Published var phase: Phase = .checking
    @Published var busy = false
    @Published var exptDirectories: [String] = []
    @Published var accounts: [AccountInfo] = []
    @Published var selectedDirectory: String?
    @Published var switchOn = false
    @Published var switchStatus = L("正在读取状态…")
    @Published var switchLoaded = false
    @Published var notice: String?
    @Published var errorMessage: String?
    @Published var technicalDetail = ""
    @Published var qq = QQState()
    @Published var extraApps: [ExtraAppInfo] = []

    var canToggle: Bool {
        phase == .ready && switchLoaded && selectedDirectory != nil && !busy
    }

    var canToggleQQ: Bool {
        qq.available && qq.loaded && !busy
    }

    var isOn: Bool { switchOn }

    // MARK: - 启动 / 检测

    func bootstrap(force: Bool = false) async {
        if busy { return }
        busy = true
        errorMessage = nil
        notice = nil
        qq.notice = nil
        qq.errorMessage = nil
        for i in extraApps.indices {
            extraApps[i].notice = nil
            extraApps[i].errorMessage = nil
        }
        if phase != .ready { phase = .checking }
        defer { busy = false }

        let result: BackendResult = await Task.detached {
            if force { WCHDResetProbe() }
            var report: NSString?
            let ok = WCBackendProbe(&report)
            let code = Int(WCBackendFailureCode())
            let text = report as String? ?? ""
            guard ok else { return .failed(code, text) }

            var diag: NSString?
            let found = WCExptDirectories(&diag) as? [String] ?? []
            let rawInfos = WCExptAccountInfos(found) as? [[String: String]] ?? []
            let infos: [AccountInfo] = found.map { dir in
                let raw = rawInfos.first { $0["directory"] == dir } ?? [:]
                let nickname = raw["nickname"] ?? ""
                let wechatId = raw["wechatId"] ?? ""
                let shortId = String(dir.split(separator: "/").dropLast().last?.prefix(8) ?? "")
                let label = raw["label"].flatMap { $0.isEmpty ? nil : $0 }
                    ?? (wechatId.isEmpty ? L("账号 %@", shortId) : wechatId)
                let detail = raw["detail"] ?? ""
                return AccountInfo(directory: dir, nickname: nickname, wechatId: wechatId, label: label, detail: detail)
            }
            let preferredQQ = UserDefaults.standard.string(forKey: Self.qqAccountPrefKey) ?? ""
            var qqDiag: NSString?
            let qqRaw = WQQGlassStatus(preferredQQ, &qqDiag) as? [String: Any] ?? [:]
            let qqAccounts: [QQAccount] = (qqRaw["accounts"] as? [[String: Any]] ?? []).compactMap { item in
                guard let uin = item["uin"] as? String, !uin.isEmpty else { return nil }
                let nickname = item["nickname"] as? String ?? ""
                let label = item["label"].flatMap { ($0 as? String)?.isEmpty == false ? ($0 as? String) : nil } ?? uin
                let detail = item["detail"] as? String ?? ""
                return QQAccount(uin: uin, nickname: nickname, label: label, detail: detail)
            }
            let qqPayload = QQPayload(
                available: (qqRaw["available"] as? NSNumber)?.boolValue ?? false,
                accounts: qqAccounts,
                selectedAccount: qqRaw["account"] as? String ?? "",
                enabled: (qqRaw["enabled"] as? NSNumber)?.boolValue ?? false,
                detail: (qqDiag as String?) ?? ""
            )
            let extras = ExtraAppsStore.probeAll()
            return .ok(found, infos, text + "\n" + (diag as String? ?? ""), qqPayload, extras)
        }.value

        switch result {
        case .failed(let code, let detail):
            technicalDetail = detail
            switchLoaded = false
            switchOn = false
            qq.available = false
            qq.accounts = []
            qq.selectedAccount = ""
            qq.loaded = false
            qq.on = false
            qq.notice = nil
            qq.errorMessage = nil
            qq.status = code == 2 ? L("需要先完成上方授权") : L("暂不可用")
            extraApps = ExtraAppsStore.placeholderAll(status: code == 2 ? L("需要先完成上方授权") : L("暂不可用"))
            if code == 2 {
                phase = .needsCarrier
                errorMessage = nil
                switchStatus = L("需要选择一次访问文件夹")
            } else if code == 1 {
                phase = .failed
                errorMessage = L("请确认使用id签或本应用bundleid与所用证书一致（推荐使用sidekite）")
                switchStatus = L("暂不可用")
            } else {
                phase = .failed
                errorMessage = L("服务暂时不可用，请稍后重试。")
                switchStatus = L("暂不可用")
            }

        case .ok(let dirs, let infos, let detail, let qqPayload, let extras):
            technicalDetail = detail + (qqPayload.detail.isEmpty ? "" : "\n── QQ ──\n" + qqPayload.detail)
            exptDirectories = dirs
            accounts = infos
            qq.available = qqPayload.available
            qq.accounts = qqPayload.accounts
            qq.selectedAccount = qqPayload.selectedAccount
            qq.loaded = qqPayload.available
            qq.on = qqPayload.enabled
            qq.status = qqPayload.available ? (qqPayload.enabled ? L("已开启") : L("未开启")) : L("未检测到 QQ 或未登录")
            if !qqPayload.selectedAccount.isEmpty {
                UserDefaults.standard.set(qqPayload.selectedAccount, forKey: Self.qqAccountPrefKey)
            }
            extraApps = extras
            guard !dirs.isEmpty else {
                phase = .failed
                errorMessage = L("没有找到微信数据。请确认已安装微信并至少登录过一次。")
                switchStatus = L("未找到微信")
                return
            }

            let stored = UserDefaults.standard.string(forKey: Self.directoryPrefKey)
            let chosen = stored.flatMap { dirs.contains($0) ? $0 : nil } ?? dirs[0]
            selectedDirectory = chosen
            UserDefaults.standard.set(chosen, forKey: Self.directoryPrefKey)
            phase = .ready
            await loadSwitchState(directory: chosen)
        }
    }

    func accountInfo(for dir: String?) -> AccountInfo? {
        guard let dir else { return nil }
        return accounts.first { $0.directory == dir }
    }

    func selectDirectory(_ dir: String) async {
        guard dir != selectedDirectory else { return }
        selectedDirectory = dir
        UserDefaults.standard.set(dir, forKey: Self.directoryPrefKey)
        notice = nil
        errorMessage = nil
        busy = true
        defer { busy = false }
        await loadSwitchState(directory: dir)
    }

    // MARK: - QQ 开关（多账号）

    func qqAccountInfo(for uin: String?) -> QQAccount? {
        guard let uin else { return nil }
        return qq.accounts.first { $0.uin == uin }
    }

    nonisolated private static func parseQQPayload(_ raw: [String: Any], detail: String) -> QQPayload {
        let accounts: [QQAccount] = (raw["accounts"] as? [[String: Any]] ?? []).compactMap { item in
            guard let uin = item["uin"] as? String, !uin.isEmpty else { return nil }
            let nickname = item["nickname"] as? String ?? ""
            let rawLabel = item["label"] as? String ?? ""
            let label = rawLabel.isEmpty ? uin : rawLabel
            let itemDetail = item["detail"] as? String ?? ""
            return QQAccount(uin: uin, nickname: nickname, label: label, detail: itemDetail)
        }
        return QQPayload(
            available: (raw["available"] as? NSNumber)?.boolValue ?? false,
            accounts: accounts,
            selectedAccount: raw["account"] as? String ?? "",
            enabled: (raw["enabled"] as? NSNumber)?.boolValue ?? false,
            detail: detail
        )
    }

    private func refreshQQStatus() async {
        let preferred = qq.selectedAccount
        let payload: QQPayload = await Task.detached {
            var diag: NSString?
            let raw = WQQGlassStatus(preferred, &diag) as? [String: Any] ?? [:]
            return Self.parseQQPayload(raw, detail: (diag as String?) ?? "")
        }.value
        qq.available = payload.available
        qq.accounts = payload.accounts
        qq.selectedAccount = payload.selectedAccount
        qq.loaded = payload.available
        qq.on = payload.enabled
        qq.status = payload.available ? (payload.enabled ? L("已开启") : L("未开启")) : L("未检测到 QQ 或未登录")
        if payload.available, !payload.selectedAccount.isEmpty {
            UserDefaults.standard.set(payload.selectedAccount, forKey: Self.qqAccountPrefKey)
        }
        if !payload.detail.isEmpty {
            technicalDetail += "\n── QQ ──\n" + payload.detail
        }
    }

    func selectQQAccount(_ uin: String) async {
        guard uin != qq.selectedAccount else { return }
        qq.selectedAccount = uin
        UserDefaults.standard.set(uin, forKey: Self.qqAccountPrefKey)
        qq.notice = nil
        qq.errorMessage = nil
        busy = true
        defer { busy = false }
        await refreshQQStatus()
    }

    func setQQSwitch(_ on: Bool) async {
        guard qq.available, qq.loaded, !busy, !qq.selectedAccount.isEmpty else {
            qq.on = !on
            return
        }
        busy = true
        defer { busy = false }
        qq.errorMessage = nil
        qq.notice = nil
        qq.on = on
        let uin = qq.selectedAccount
        let label = qqAccountInfo(for: uin)?.label ?? uin

        let result: OperationResult = await Task.detached {
            var log: NSString?
            let ok = WQQGlassSetEnabled(uin, on, &log)
            let text = (log as String?) ?? ""
            return ok ? .ok(text) : .failed(L("QQ 设置失败"), text)
        }.value

        switch result {
        case .ok(let log):
            if !log.isEmpty {
                technicalDetail += "\n" + log
            }
            await refreshQQStatus()
            qq.errorMessage = nil
            qq.notice = on ? L("QQ 账号 %@ 已开启。请彻底退出 QQ，再重新打开。", label)
                           : L("QQ 账号 %@ 已关闭。请彻底退出 QQ，再重新打开。", label)
        case .failed(let message, let log):
            if !log.isEmpty {
                technicalDetail += "\n" + log
            }
            await refreshQQStatus()
            qq.notice = nil
            qq.errorMessage = L("%@。请确认 QQ 已完全退出后重试。", message)
        }
    }

    // MARK: - 其他应用开关

    func canToggleExtra(_ app: ExtraAppInfo) -> Bool {
        app.available && !busy
    }

    func setExtraEnabled(_ id: String, _ on: Bool) async {
        guard let app = extraApps.first(where: { $0.id == id }), app.available, !busy else { return }
        busy = true
        defer { busy = false }
        var notice: String?
        var errorMessage: String?
        let result: (ok: Bool, detail: String) = await Task.detached {
            ExtraAppsStore.setEnabled(id, on)
        }.value
        let probed: ExtraAppInfo = await Task.detached {
            ExtraAppsStore.probeSingle(id)
        }.value
        if let idx = extraApps.firstIndex(where: { $0.id == id }) {
            var updated = probed
            if result.ok {
                notice = result.detail
            } else {
                errorMessage = result.detail
            }
            updated.notice = notice
            updated.errorMessage = errorMessage
            extraApps[idx] = updated
        }
    }

    // MARK: - 选择载体文件夹

    func selectCarrier(_ url: URL) async {
        busy = true
        defer { busy = false }
        let ok = await Task.detached {
            WCHDSetCarrierURL(url)
        }.value
        if ok {
            phase = .checking
            errorMessage = nil
            await bootstrap(force: true)
        } else {
            phase = .needsCarrier
            errorMessage = L("这个位置不能作为访问凭证。请选择「我的 iPhone」或 iCloud 云盘里的文件夹后重试。")
        }
    }

    // MARK: - 开关（开 = 修改，关 = 还原）

    private func recordKey(_ key: String, _ dir: String) -> String {
        "liquidglasshelper.toggle.\(dir).\(key)"
    }

    private func loadRecord(_ key: String, _ dir: String) -> ToggleRecord? {
        guard let data = UserDefaults.standard.data(forKey: recordKey(key, dir)) else { return nil }
        return try? JSONDecoder().decode(ToggleRecord.self, from: data)
    }

    private func saveRecord(_ record: ToggleRecord, _ key: String, _ dir: String) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(data, forKey: recordKey(key, dir))
    }

    private func clearRecord(_ key: String, _ dir: String) {
        UserDefaults.standard.removeObject(forKey: recordKey(key, dir))
    }

    private func loadSwitchState(directory dir: String) async {
        let key = WCExptKeyLiquidGlass
        let state = await Task.detached {
            WCExptInsert.state(forKey: key, inDirectory: dir)
        }.value

        switchLoaded = true
        if !state.exists {
            switchOn = false
            switchStatus = L("当前未开启")
        } else if let value = state.value {
            let on = (Int(value) ?? 0) != 0
            switchOn = on
            switchStatus = on ? L("已开启") : L("当前未开启")
        } else {
            switchOn = false
            switchStatus = L("当前未开启")
        }
    }

    /// 开 = 写入/覆盖为 1；关 = 还原到修改前的状态。
    func setSwitch(_ on: Bool) async {
        guard let dir = selectedDirectory, phase == .ready else {
            switchOn = !on
            return
        }
        busy = true
        defer { busy = false }
        errorMessage = nil
        notice = nil
        switchOn = on

        let key = WCExptKeyLiquidGlass
        let result: OperationResult

        if on {
            if loadRecord(key, dir) == nil {
                let state = await Task.detached {
                    WCExptInsert.state(forKey: key, inDirectory: dir)
                }.value
                let record = ToggleRecord(
                    existed: state.exists,
                    exptId: state.exptId ?? WCExptInsert.defaultExptId(),
                    itemBase64: state.itemBytes?.base64EncodedString()
                )
                saveRecord(record, key, dir)
            }

            result = await Task.detached {
                let r = WCExptInsert.writeKey(key, value: "1", inDirectory: dir)
                return r.ok ? .ok(r.log) : .failed(L("开启失败"), r.log)
            }.value

            switch result {
            case .ok(let log):
                technicalDetail = log
                await loadSwitchState(directory: dir)
                notice = L("已开启。请彻底退出微信，再重新打开。")
            case .failed(let message, let log):
                technicalDetail = log
                switchOn = false
                errorMessage = L("%@。请确认微信已完全退出后重试。", message)
            }
        } else {
            if let record = loadRecord(key, dir) {
                let itemBytes = record.itemBase64.flatMap { Data(base64Encoded: $0) }
                result = await Task.detached {
                    let r = WCExptInsert.restoreKey(key,
                                                    exptId: record.exptId,
                                                    itemBytes: itemBytes,
                                                    inDirectory: dir)
                    return r.ok ? .ok(r.log) : .failed(L("关闭失败"), r.log)
                }.value
                if case .ok = result { clearRecord(key, dir) }
            } else {
                result = await Task.detached {
                    let r = WCExptInsert.writeKey(key, value: "0", inDirectory: dir)
                    return r.ok ? .ok(r.log) : .failed(L("关闭失败"), r.log)
                }.value
            }

            switch result {
            case .ok(let log):
                technicalDetail = log
                await loadSwitchState(directory: dir)
                notice = L("已关闭。请彻底退出微信，再重新打开。")
            case .failed(let message, let log):
                technicalDetail = log
                switchOn = true
                errorMessage = L("%@。请确认微信已完全退出后重试。", message)
            }
        }
    }

    /// 仅用于错误详情复制，不展示日志面板。
    var diagnosticText: String {
        var parts: [String] = []
        if let errorMessage { parts.append(errorMessage) }
        if let qqError = qq.errorMessage { parts.append(qqError) }
        for app in extraApps {
            if let err = app.errorMessage { parts.append("\(app.name)：\(err)") }
        }
        parts.append(L("系统：%@", ProcessInfo.processInfo.operatingSystemVersionString))
        parts.append(WCHDSignatureSnapshot())
        parts.append(WCBackendStatus())
        if !technicalDetail.isEmpty { parts.append(technicalDetail) }
        return parts.joined(separator: "\n\n")
    }
}
