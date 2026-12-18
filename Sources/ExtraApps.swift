//
//  ExtraApps.swift
//  第三方应用的液态玻璃本地配置开关：淘宝、X、微博、小红书。
//  部分格式处理参考 GPL-3.0 的 QQGlassHelper / WBDuoGlass / XHSDuoGlass / GlassHelper-Rebuilt。
//

import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#endif

enum ExtraAppID: String, CaseIterable {
    case taobao
    case twitter
    case weibo
    case xhs
    case bili
    case dp
    case tiktok

    var displayName: String {
        switch self {
        case .taobao: return L("淘宝")
        case .twitter: return "X"
        case .weibo: return L("微博")
        case .xhs: return L("小红书")
        case .bili: return L("哔哩哔哩")
        case .dp: return L("大众点评")
        case .tiktok: return "TikTok"
        }
    }

    var symbolName: String {
        switch self {
        case .taobao: return "bag.fill"
        case .twitter: return "xmark"
        case .weibo: return "eye.fill"
        case .xhs: return "book.fill"
        case .bili: return "play.rectangle.fill"
        case .dp: return "fork.knife"
        case .tiktok: return "music.note"
        }
    }
}

struct ExtraAppInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let symbol: String
    var available: Bool
    var enabled: Bool
    var status: String
    var detail: String = ""
    var notice: String? = nil
    var errorMessage: String? = nil
}

enum ExtraAppError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

enum ExtraAppsStore {
    // MARK: - 通用文件辅助

    static func container(_ cacheKey: String, _ groups: [[String]]) -> String? {
        return WCAppContainerFind(cacheKey, groups, nil)
    }

    static func readData(_ path: String) -> Data? {
        return try? Data(contentsOf: URL(fileURLWithPath: path))
    }

    static func writeDataAtomic(_ data: Data, _ path: String, permissions: Int? = nil) -> Bool {
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            if let permissions {
                try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
            }
            return true
        } catch {
            return false
        }
    }

    static func fileExists(_ path: String) -> Bool {
        return FileManager.default.fileExists(atPath: path)
    }

    static func readPlist(_ path: String) -> (NSMutableDictionary, PropertyListSerialization.PropertyListFormat)? {
        guard let data = readData(path) else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let object = try? PropertyListSerialization.propertyList(
            from: data,
            options: [.mutableContainersAndLeaves],
            format: &format
        ) else { return nil }
        guard let dict = object as? NSMutableDictionary else { return nil }
        return (dict, format)
    }

    static func writePlist(_ dict: NSDictionary,
                           format: PropertyListSerialization.PropertyListFormat,
                           path: String) -> Bool {
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: dict,
            format: format,
            options: 0
        ) else { return false }
        return writeDataAtomic(data, path)
    }

    // MARK: - 探测/切换入口

    static func probeAll() -> [ExtraAppInfo] {
        return ExtraAppID.allCases.map { probeSingle($0.rawValue) }
    }

    static func probeSingle(_ rawID: String) -> ExtraAppInfo {
        guard let app = ExtraAppID(rawValue: rawID) else {
            return ExtraAppInfo(id: rawID, name: rawID, symbol: "questionmark", available: false,
                                enabled: false, status: L("未知应用"))
        }
        let result = probe(app)
        return ExtraAppInfo(
            id: app.rawValue,
            name: app.displayName,
            symbol: app.symbolName,
            available: result.available,
            enabled: result.enabled,
            status: result.status,
            detail: result.detail
        )
    }

    static func placeholderAll(status: String) -> [ExtraAppInfo] {
        return ExtraAppID.allCases.map { app in
            ExtraAppInfo(id: app.rawValue, name: app.displayName, symbol: app.symbolName,
                         available: false, enabled: false, status: status)
        }
    }

    struct ProbeResult {
        var available: Bool
        var enabled: Bool
        var status: String
        var detail: String = ""
    }

    private static func probe(_ app: ExtraAppID) -> ProbeResult {
        switch app {
        case .twitter: return twitterProbe()
        case .weibo: return weiboProbe()
        case .taobao: return taobaoProbe()
        case .xhs: return xhsProbe()
        case .bili: return biliProbe()
        case .dp: return dpProbe()
        case .tiktok: return tiktokProbe()
        }
    }

    static func setEnabled(_ rawID: String, _ enabled: Bool) -> (ok: Bool, detail: String) {
        guard let app = ExtraAppID(rawValue: rawID) else {
            return (false, L("未知应用"))
        }
        do {
            switch app {
            case .twitter:
                try twitterApply(enabled)
                return (true, enabled ? L("X 已开启。请彻底退出 X，再重新打开。") : L("X 已关闭。请彻底退出 X，再重新打开。"))
            case .weibo:
                try weiboApply(enabled)
                return (true, enabled ? L("微博已开启。请彻底退出微博，再重新打开。") : L("微博已关闭。请彻底退出微博，再重新打开。"))
            case .taobao:
                try taobaoApply(enabled)
                return (true, enabled ? L("淘宝已开启。请彻底退出淘宝，再重新打开。") : L("淘宝已关闭。请彻底退出淘宝，再重新打开。"))
            case .xhs:
                guard xhsCanApply() else {
                    return (false, L("官方小红书液态玻璃要求 iOS 27.1 及以上；未检测到可用的绕过插件。"))
                }
                try xhsApply(enabled)
                return (true, enabled ? L("小红书已开启。请彻底退出小红书，再重新打开。") : L("小红书已关闭。请彻底退出小红书，再重新打开。"))
            case .bili:
                try biliApply(enabled)
                return (true, enabled ? L("哔哩哔哩已开启。请彻底退出哔哩哔哩，再重新打开。") : L("哔哩哔哩已关闭。请彻底退出哔哩哔哩，再重新打开。"))
            case .dp:
                try dpApply(enabled)
                return (true, enabled ? L("大众点评已开启。请彻底退出大众点评，再重新打开。") : L("大众点评已关闭。请彻底退出大众点评，再重新打开。"))
            case .tiktok:
                try tiktokApply(enabled)
                return (true, enabled ? L("TikTok 已开启。请彻底退出 TikTok，再重新打开。") : L("TikTok 已关闭。请彻底退出 TikTok，再重新打开。"))
            }
        } catch {
            return (false, error.localizedDescription)
        }
    }
}

// MARK: - X / Twitter

/// 解析并改写 X 的 TFSFeatureSwitches NSKeyedArchiver。
/// 逻辑移植自 QQGlassHelper 1.5.6 / GlassHelper-Rebuilt（GPL-3.0）。
private final class TwitterArchive {
    typealias TypeFn = @convention(c) () -> UInt
    typealias ValueFn = @convention(c) (UnsafeRawPointer) -> UInt32
    typealias CreateFn = @convention(c) (UnsafeRawPointer?, UInt32) -> UnsafeRawPointer?

    let uidType: TypeFn
    let uidValue: ValueFn
    let uidCreate: CreateFn
    let archive: NSMutableDictionary
    let objects: NSMutableArray
    let root: NSMutableDictionary
    var overrideValues: NSMutableDictionary?
    let originalCount: Int
    private(set) var parsedAccount: String = ""

    static let mainKey = "ios_liquid_glass_redesign_enabled"
    static let secondKey = "dummy_test1"
    static let secondEncoded = "N2QyNUhJZlh1NmNoaGQyRUx6R0VsS0c4ckNucGowaHBfaWZfeW91X2FyZV9yZWFkaW5nX3RoaXNfeW91X2hhdmVfdG9vX211Y2hfZnJlZV90aW1lX2dldF9hX2pvYl9hbmRfZm9sbG93X21ubWl0eXVzaGtpbl9vbl94XyU+W1t8LiVgPi99OjxfO15dI0AtPiYjPiwpeyMoJF4j"

    init(data: Data) throws {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024,
              let handle = dlopen(nil, RTLD_LAZY),
              let type = dlsym(handle, "_CFKeyedArchiverUIDGetTypeID"),
              let value = dlsym(handle, "_CFKeyedArchiverUIDGetValue"),
              let create = dlsym(handle, "_CFKeyedArchiverUIDCreate") else {
            throw ExtraAppError.failed(L("系统归档 API 不可用"))
        }
        uidType = unsafeBitCast(type, to: TypeFn.self)
        uidValue = unsafeBitCast(value, to: ValueFn.self)
        uidCreate = unsafeBitCast(create, to: CreateFn.self)
        guard let doc = try PropertyListSerialization.propertyList(
            from: data,
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? NSMutableDictionary,
              doc["$archiver"] as? String == "NSKeyedArchiver",
              let table = doc["$objects"] as? NSMutableArray,
              let top = doc["$top"] as? NSDictionary,
              let rootRef = top["root"],
              table.count > 0, table.count <= 500000 else {
            throw ExtraAppError.failed(L("不是支持的 X 归档格式"))
        }
        archive = doc
        objects = table
        originalCount = table.count
        guard CFGetTypeID(rootRef as CFTypeRef) == uidType() else {
            throw ExtraAppError.failed(L("X 根引用不是 UID"))
        }
        let rootIndex = Int(uidValue(Unmanaged.passUnretained(rootRef as AnyObject).toOpaque()))
        guard rootIndex >= 0, rootIndex < table.count,
              let rootDictionary = table[rootIndex] as? NSMutableDictionary else {
            throw ExtraAppError.failed(L("X 根对象结构不兼容"))
        }
        root = rootDictionary
        guard ["TFSFeatureSwitches", "TFSFeatureSwitchesPersistable"].contains(
            try Self.archiveClassName(of: root, objects: table, value: uidValue, type: uidType)
        ) else {
            throw ExtraAppError.failed(L("X 归档根类不兼容"))
        }
        guard let accountRef = root["accountID"],
              let accountID = try Self.resolve(accountRef, objects: table, value: uidValue, type: uidType) as? String,
              !accountID.isEmpty else {
            throw ExtraAppError.failed(L("X 归档账号缺失"))
        }
        parsedAccount = accountID
        guard let configRef = root["config"],
              let config = try Self.resolve(configRef, objects: table, value: uidValue, type: uidType) as? NSDictionary,
              try Self.archiveClassName(of: config, objects: table, value: uidValue, type: uidType) == "TFSFeatureSwitchesConfig",
              let values = config["values"] else {
            throw ExtraAppError.failed(L("X 主灰度配置结构不兼容"))
        }
        _ = try Self.dictionary(values, objects: table, value: uidValue, type: uidType)
        if let overrideRef = root["overrideConfig"],
           let override = try Self.resolve(overrideRef, objects: table, value: uidValue, type: uidType) as? NSDictionary,
           try Self.archiveClassName(of: override, objects: table, value: uidValue, type: uidType) == "TFSFeatureSwitchesConfig",
           let values = override["values"] {
            overrideValues = try Self.dictionary(values, objects: table, value: uidValue, type: uidType)
        } else if let ref = root["overrideConfig"],
                  (try Self.resolve(ref, objects: table, value: uidValue, type: uidType) as? String) != "$null" {
            if let override = try Self.resolve(ref, objects: table, value: uidValue, type: uidType) as? NSDictionary,
               try Self.archiveClassName(of: override, objects: table, value: uidValue, type: uidType) == "TFSFeatureSwitchesConfig",
               let values = override["values"] {
                overrideValues = try Self.dictionary(values, objects: table, value: uidValue, type: uidType)
            } else {
                throw ExtraAppError.failed(L("X 覆盖配置结构不兼容"))
            }
        }
    }

    private static func resolve(_ reference: Any, objects: NSArray, value: ValueFn, type: TypeFn) throws -> Any {
        guard CFGetTypeID(reference as CFTypeRef) == type() else {
            throw ExtraAppError.failed(L("X 对象引用不是 UID"))
        }
        let index = Int(value(Unmanaged.passUnretained(reference as AnyObject).toOpaque()))
        guard index >= 0, index < objects.count else {
            throw ExtraAppError.failed(L("X 对象引用越界"))
        }
        return objects[index]
    }

    private func resolve(_ reference: Any) throws -> Any {
        return try Self.resolve(reference, objects: objects, value: uidValue, type: uidType)
    }

    private static func archiveClassName(of object: NSDictionary, objects: NSArray, value: ValueFn, type: TypeFn) throws -> String {
        guard let ref = object["$class"],
              let cls = try resolve(ref, objects: objects, value: value, type: type) as? NSDictionary,
              let name = cls["$classname"] as? String else {
            throw ExtraAppError.failed(L("X 对象缺少归档类"))
        }
        return name
    }

    private func archiveClassName(of object: NSDictionary) throws -> String {
        return try Self.archiveClassName(of: object, objects: objects, value: uidValue, type: uidType)
    }

    private static func dictionary(_ reference: Any, objects: NSArray, value: ValueFn, type: TypeFn) throws -> NSMutableDictionary {
        guard let object = try resolve(reference, objects: objects, value: value, type: type) as? NSDictionary,
              ["NSDictionary", "NSMutableDictionary"].contains(try archiveClassName(of: object, objects: objects, value: value, type: type)),
              let keys = object["NS.keys"] as? NSArray,
              let values = object["NS.objects"] as? NSArray,
              keys.count == values.count else {
            throw ExtraAppError.failed(L("X 灰度字典结构不兼容"))
        }
        let result = NSMutableDictionary()
        for i in 0..<keys.count {
            guard let key = try resolve(keys[i], objects: objects, value: value, type: type) as? String else {
                throw ExtraAppError.failed(L("X 灰度字典键无效"))
            }
            result[key] = values[i]
        }
        return result
    }

    private func add(_ value: Any) throws -> AnyObject {
        guard objects.count < Int(UInt32.max), let ptr = uidCreate(nil, UInt32(objects.count)) else {
            throw ExtraAppError.failed(L("创建归档 UID 失败"))
        }
        let ref = Unmanaged<AnyObject>.fromOpaque(ptr).takeRetainedValue()
        objects.add(value)
        return ref
    }

    private func classReference(_ name: String) throws -> AnyObject {
        return try add(["$classname": name, "$classes": [name, "NSObject"]])
    }

    private func dictionaryReference(_ dict: NSDictionary) throws -> AnyObject {
        let keys = dict.allKeys.compactMap { $0 as? String }.sorted()
        guard keys.count == dict.count else { throw ExtraAppError.failed(L("X 字典键类型异常")) }
        let refs = try keys.map { try add($0) }
        let vals = try keys.map { key -> Any in
            guard let value = dict[key] else { throw ExtraAppError.failed(L("X 字典值缺失")) }
            return value
        }
        return try add(["$class": try classReference("NSDictionary"), "NS.keys": refs, "NS.objects": vals])
    }

    func mainOverrideValue() throws -> Bool? {
        guard let overrides = overrideValues, let ref = overrides[Self.mainKey] else { return nil }
        guard let object = try resolve(ref) as? NSDictionary,
              try archiveClassName(of: object) == "TFSFeatureSwitchesValue",
              let valueRef = object["value"],
              let value = try resolve(valueRef) as? NSNumber else { return nil }
        return value.boolValue
    }

    func patch(enabled: Bool) throws -> Data {
        let overrides = overrideValues ?? NSMutableDictionary()
        let mainClass = try classReference("TFSFeatureSwitchesValue")
        let mainValue = try add(NSNumber(value: enabled))
        let mainRef = try add(["$class": mainClass, "value": mainValue])
        overrides[Self.mainKey] = mainRef
        if enabled {
            guard let bytes = Data(base64Encoded: Self.secondEncoded),
                  let second = String(data: bytes, encoding: .utf8) else {
                throw ExtraAppError.failed(L("X 第二灰度常量解码失败"))
            }
            let secondClass = try classReference("TFSFeatureSwitchesValue")
            let secondValue = try add(second)
            let secondRef = try add(["$class": secondClass, "value": secondValue])
            overrides[Self.secondKey] = secondRef
        }
        let overrideClass = try classReference("TFSFeatureSwitchesConfig")
        root["overrideConfig"] = try add(["$class": overrideClass, "values": try dictionaryReference(overrides)])
        guard let output = try? PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0) else {
            throw ExtraAppError.failed(L("X 归档序列化失败"))
        }
        let check = try TwitterArchive(data: output)
        guard check.parsedAccount == parsedAccount, try check.mainOverrideValue() == enabled else {
            throw ExtraAppError.failed(L("X 归档写后校验失败"))
        }
        return output
    }
}

private extension ExtraAppsStore {
    struct TwitterContainer {
        let container: String
        let prefsPath: String
        let prefsFormat: PropertyListSerialization.PropertyListFormat
        let prefs: NSMutableDictionary
        let archivePaths: [String]
        let currentAccount: String
    }

    static func twitterContainers() -> [TwitterContainer] {
        var result: [TwitterContainer] = []
        let containers = WCAllAppDataContainers(nil)
        for container in containers {
            let cfgDir = container + "/Documents/com.twitter.TFSFeatureSwitches.config"
            let prefsDir = container + "/Library/Preferences"
            let dotOne = prefsDir + "/com.atebits.Tweetie2.1.plist"
            let base = prefsDir + "/com.atebits.Tweetie2.plist"
            let prefsPath: String
            if fileExists(base) {
                prefsPath = base
            } else if fileExists(dotOne) {
                prefsPath = dotOne
            } else {
                continue
            }
            guard fileExists(cfgDir), let (prefs, format) = readPlist(prefsPath) else { continue }
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: cfgDir)) ?? []).sorted()
            let prefix = "app.featureswitches.4."
            let archives = names.filter { $0.hasPrefix(prefix) && $0 != prefix + "- guest -" }
                .map { cfgDir + "/" + $0 }
            if archives.isEmpty { continue }
            let current = prefs["currentAccountID"] as? String ?? ""
            result.append(TwitterContainer(container: container, prefsPath: prefsPath,
                                           prefsFormat: format, prefs: prefs,
                                           archivePaths: archives, currentAccount: current))
        }
        return result
    }

    static func twitterArchiveState(_ path: String) -> (enabled: Bool, account: String)? {
        guard let data = readData(path), let archive = try? TwitterArchive(data: data) else { return nil }
        let main = (try? archive.mainOverrideValue()) ?? nil
        return (main ?? false, archive.parsedAccount)
    }

    static func twitterProbe() -> ProbeResult {
        let containers = twitterContainers()
        guard !containers.isEmpty else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        var allEnabled = true
        var anyValid = false
        var accountLabel = ""
        for c in containers {
            for path in c.archivePaths {
                guard let state = twitterArchiveState(path) else { continue }
                anyValid = true
                if !state.enabled { allEnabled = false }
                if state.account == c.currentAccount { accountLabel = state.account }
            }
            if let gate = c.prefs["T1LiquidGlassRedesignPersistedGate"] as? NSNumber, !gate.boolValue {
                allEnabled = false
            }
        }
        guard anyValid else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        return ProbeResult(available: true, enabled: allEnabled, status: allEnabled ? L("已开启") : L("未开启"),
                           detail: accountLabel.isEmpty ? "" : L("当前账号：%@", accountLabel))
    }

    static func twitterApply(_ enabled: Bool) throws {
        let containers = twitterContainers()
        guard !containers.isEmpty else { throw ExtraAppError.failed(L("未找到 X 账号配置")) }
        var backups: [(String, Data)] = []
        do {
            for c in containers {
                for path in c.archivePaths {
                    guard let data = readData(path), let archive = try? TwitterArchive(data: data) else { continue }
                    let patched = try archive.patch(enabled: enabled)
                    guard writeDataAtomic(patched, path) else {
                        throw ExtraAppError.failed(L("写入 X 灰度归档失败（X 可能正在运行）"))
                    }
                    backups.append((path, data))
                }
                let originalPrefs = c.prefs.copy() as? NSDictionary
                c.prefs["T1LiquidGlassRedesignPersistedGate"] = NSNumber(value: enabled)
                guard writePlist(c.prefs, format: c.prefsFormat, path: c.prefsPath) else {
                    throw ExtraAppError.failed(L("写入 X 偏好设置失败"))
                }
                if let originalPrefs,
                   let data = try? PropertyListSerialization.data(fromPropertyList: originalPrefs,
                                                                  format: c.prefsFormat, options: 0) {
                    backups.append((c.prefsPath, data))
                }
            }
        } catch {
            for (path, data) in backups { _ = writeDataAtomic(data, path) }
            throw error
        }
    }
}

// MARK: - 微博

private extension ExtraAppsStore {
    static let weiboKeys = [
        "p_current_liquidGlass_tab_enable",
        "p_feed_detail_dyna_bottom_bar_glass_search_enable",
        "p_enable_feed_detail_glass_height",
    ]

    static func weiboContext() -> String? {
        return container("liquidglasshelper.container.weibo", [["Library/Preferences/com.sina.weibo.plist"]])
    }

    static func weiboABFiles(_ prefsDir: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: prefsDir)) ?? []
        return names.filter { $0 == "WBAB2GlobalConfiguration.plist" || $0.hasSuffix("_WBAB2Configuration.plist") }.sorted()
    }

    static func weiboBool(_ value: Any?) -> Bool {
        if let s = value as? String {
            return s.lowercased() == "true" || s == "1"
        }
        if let n = value as? NSNumber { return n.boolValue }
        return false
    }

    static func weiboProbe() -> ProbeResult {
        guard let container = weiboContext() else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        let prefsDir = container + "/Library/Preferences"
        let abFiles = weiboABFiles(prefsDir)
        var available = false
        var enabled = false
        for name in abFiles {
            guard let (root, _) = readPlist(prefsDir + "/" + name),
                  let ab = root["WBAB2ServerABDictionaryConfiguration"] as? NSDictionary else { continue }
            available = true
            if weiboBool(ab["p_current_liquidGlass_tab_enable"]) { enabled = true }
        }
        if !available, let (main, _) = readPlist(prefsDir + "/com.sina.weibo.plist") {
            for key in main.allKeys {
                guard let k = key as? String, k.hasPrefix("com.mobileconfig.alchemy.session-user-"),
                      let session = main[k] as? NSDictionary,
                      let datas = session["datas"] as? NSArray else { continue }
                available = true
                for item in datas {
                    guard let row = item as? NSDictionary, let n = row["name"] as? String,
                          weiboKeys.contains(n) else { continue }
                    if n == "p_current_liquidGlass_tab_enable" && weiboBool(row["values"]) { enabled = true }
                }
            }
        }
        guard available else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        return ProbeResult(available: true, enabled: enabled, status: enabled ? L("已开启") : L("未开启"),
                           detail: abFiles.isEmpty ? L("Alchemy 会话") : L("%@ 份 AB 配置", "\(abFiles.count)"))
    }

    static func weiboApply(_ enabled: Bool) throws {
        guard let container = weiboContext() else {
            throw ExtraAppError.failed(L("未找到微博数据容器"))
        }
        let prefsDir = container + "/Library/Preferences"
        let abFiles = weiboABFiles(prefsDir)
        let mainPath = prefsDir + "/com.sina.weibo.plist"
        var backups: [(String, Data)] = []
        var changed = 0
        let valueString = enabled ? "true" : "false"
        let boolValue = NSNumber(value: enabled)
        do {
            for name in abFiles {
                let path = prefsDir + "/" + name
                guard let original = readData(path), let (root, format) = readPlist(path) else { continue }
                let ab: NSMutableDictionary
                if let existing = root["WBAB2ServerABDictionaryConfiguration"] as? NSMutableDictionary {
                    ab = existing
                } else if root["WBAB2ServerABDictionaryConfiguration"] == nil {
                    ab = NSMutableDictionary()
                    root["WBAB2ServerABDictionaryConfiguration"] = ab
                } else {
                    throw ExtraAppError.failed(L("微博 AB 字典损坏：%@", name))
                }
                for key in weiboKeys { ab[key] = valueString }
                guard writePlist(root, format: format, path: path) else {
                    throw ExtraAppError.failed(L("写入微博 AB 配置失败：%@", name))
                }
                backups.append((path, original))
                changed += 1
            }
            if let original = readData(mainPath), let (main, format) = readPlist(mainPath) {
                var touched = false
                for key in main.allKeys {
                    guard let k = key as? String, k.hasPrefix("com.mobileconfig.alchemy.session-user-"),
                          let session = main[k] as? NSMutableDictionary,
                          let datas = session["datas"] as? NSMutableArray else { continue }
                    for item in datas {
                        guard let row = item as? NSMutableDictionary, let name = row["name"] as? String,
                              weiboKeys.contains(name) else { continue }
                        row["values"] = boolValue
                        touched = true
                    }
                }
                if touched {
                    guard writePlist(main, format: format, path: mainPath) else {
                        throw ExtraAppError.failed(L("写入微博 Alchemy 配置失败"))
                    }
                    backups.append((mainPath, original))
                    changed += 1
                }
            }
            guard changed > 0 else {
                throw ExtraAppError.failed(L("未发现微博 AB 或已有 Alchemy 实验配置"))
            }
        } catch {
            for (path, original) in backups { _ = writeDataAtomic(original, path) }
            throw error
        }
    }
}

// MARK: - 淘宝

private extension ExtraAppsStore {
    static let tbOn: [String: String] = [
        "DeprecatedSystemTabV2": "false",
        "enableFoldableCustomTabBar": "false",
        "enableIPadCustomTabBar": "false",
        "enableLiquidGlassOverlayTouchPriority": "true",
        "enablePreserveSystemTabbarContainer": "true",
        "enableSystemTabBarStackedLayout": "true",
    ]
    static let tbOff: [String: String] = [
        "DeprecatedSystemTabV2": "true",
        "enableFoldableCustomTabBar": "false",
        "enableIPadCustomTabBar": "true",
        "enableLiquidGlassOverlayTouchPriority": "true",
        "enablePreserveSystemTabbarContainer": "true",
        "enableSystemTabBarStackedLayout": "true",
    ]

    static func taobaoContext() -> (container: String, orangeDir: String)? {
        let groups = [["Library/Preferences/com.taobao.taobao4iphone.plist", "Documents/orange_storage"]]
        guard let container = container("liquidglasshelper.container.taobao", groups) else { return nil }
        return (container, container + "/Documents/orange_storage")
    }

    struct TBPair {
        let configName: String
        let launchName: String
    }

    static func taobaoPairs(_ orangeDir: String) -> [TBPair] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: orangeDir)) ?? []
        let regex = try? NSRegularExpression(pattern: "^orange_config_([0-9]+)_([0-9]+)_TBUIKitConfig\\.json$")
        var pairs: [TBPair] = []
        for name in names.sorted() {
            let ns = name as NSString
            guard let match = regex?.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) else { continue }
            let n1 = ns.substring(with: match.range(at: 1))
            let n2 = ns.substring(with: match.range(at: 2))
            let launch = "orange_launch_configs_\(n1)_\(n2).json"
            if names.contains(launch) {
                pairs.append(TBPair(configName: name, launchName: launch))
            }
        }
        return pairs
    }

    static func tbRewrite(_ object: NSMutableDictionary, enabled: Bool) throws {
        guard object["name"] as? String == "TBUIKitConfig",
              let content = object["content"] as? NSMutableDictionary else {
            throw ExtraAppError.failed(L("淘宝 TBUIKitConfig 结构不兼容"))
        }
        let values = enabled ? tbOn : tbOff
        for (key, value) in values {
            if let previous = content[key], !(previous is String) {
                throw ExtraAppError.failed(L("淘宝字段类型不是字符串：%@", key))
            }
            content[key] = value
        }
    }

    static func tbVisit(_ object: Any, enabled: Bool, found: inout Int, depth: Int) throws {
        guard depth < 64 else { throw ExtraAppError.failed(L("淘宝 Orange 配置嵌套过深")) }
        if let dict = object as? NSMutableDictionary {
            if dict["name"] as? String == "TBUIKitConfig" {
                found += 1
                if found > 1 { return }
                try tbRewrite(dict, enabled: enabled)
                return
            }
            for key in dict.allKeys {
                if let value = dict[key] { try tbVisit(value, enabled: enabled, found: &found, depth: depth + 1) }
            }
        } else if let array = object as? NSMutableArray {
            for value in array { try tbVisit(value, enabled: enabled, found: &found, depth: depth + 1) }
        }
    }

    static func taobaoProbe() -> ProbeResult {
        guard let ctx = taobaoContext() else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        let pairs = taobaoPairs(ctx.orangeDir)
        guard !pairs.isEmpty else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        var enabled = false
        var valid = 0
        for pair in pairs {
            guard let data = readData(ctx.orangeDir + "/" + pair.configName),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? NSDictionary,
                  obj["name"] as? String == "TBUIKitConfig",
                  let content = obj["content"] as? NSDictionary else { continue }
            valid += 1
            if let value = content["DeprecatedSystemTabV2"] as? String, value == "false" {
                enabled = true
            }
        }
        guard valid > 0 else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        return ProbeResult(available: true, enabled: enabled, status: enabled ? L("已开启") : L("未开启"),
                           detail: L("橙色配置 %@ 份", "\(valid)"))
    }

    static func taobaoApply(_ enabled: Bool) throws {
        guard let ctx = taobaoContext() else {
            throw ExtraAppError.failed(L("未找到淘宝数据容器"))
        }
        let pairs = taobaoPairs(ctx.orangeDir)
        guard !pairs.isEmpty else {
            throw ExtraAppError.failed(L("未发现淘宝 Orange TBUIKitConfig 配置"))
        }
        var backups: [(String, Data)] = []
        var writtenLaunch: Set<String> = []
        do {
            for pair in pairs {
                let configPath = ctx.orangeDir + "/" + pair.configName
                let launchPath = ctx.orangeDir + "/" + pair.launchName
                guard let configOriginal = readData(configPath),
                      let configObj = try JSONSerialization.jsonObject(with: configOriginal, options: [.mutableContainers]) as? NSMutableDictionary,
                      let launchOriginal = readData(launchPath),
                      let launchObj = try JSONSerialization.jsonObject(with: launchOriginal, options: [.mutableContainers]) as? NSMutableDictionary else {
                    throw ExtraAppError.failed(L("读取淘宝 Orange 缓存失败"))
                }
                try tbRewrite(configObj, enabled: enabled)
                let configData = try JSONSerialization.data(withJSONObject: configObj, options: [.sortedKeys])
                guard (try? JSONSerialization.jsonObject(with: configData)) != nil else {
                    throw ExtraAppError.failed(L("淘宝配置 JSON 校验失败"))
                }

                var found = 0
                try tbVisit(launchObj, enabled: enabled, found: &found, depth: 0)
                guard found == 1 else {
                    throw ExtraAppError.failed(L("淘宝启动缓存 TBUIKitConfig 数量异常（%@）", "\(found)"))
                }
                let launchData = try JSONSerialization.data(withJSONObject: launchObj, options: [.sortedKeys])
                guard (try? JSONSerialization.jsonObject(with: launchData)) != nil else {
                    throw ExtraAppError.failed(L("淘宝启动缓存 JSON 校验失败"))
                }

                guard writeDataAtomic(configData, configPath) else {
                    throw ExtraAppError.failed(L("写入淘宝配置失败：%@", pair.configName))
                }
                backups.append((configPath, configOriginal))
                if !writtenLaunch.contains(launchPath) {
                    guard writeDataAtomic(launchData, launchPath) else {
                        throw ExtraAppError.failed(L("写入淘宝启动缓存失败：%@", pair.launchName))
                    }
                    backups.append((launchPath, launchOriginal))
                    writtenLaunch.insert(launchPath)
                }
            }
        } catch {
            for (path, original) in backups { _ = writeDataAtomic(original, path) }
            throw error
        }
    }
}
