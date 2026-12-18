//
//  ExtraAppsMore.swift
//  更多应用支持：哔哩哔哩（国内版 / 国际版）、大众点评、TikTok。
//  B 站 dd_core_data 补丁与大众点评 Halo 补丁逻辑参考 GlassForSlabs（GPL-3.0-or-later）。
//

import Foundation
import CoreFoundation
import SQLite3
#if canImport(Darwin)
import Darwin
#endif

// MARK: - 通用辅助

extension ExtraAppsStore {
    private static let extraBackupRoot = "ExtraBackups"

    static func extraBackupDir(_ name: String) -> String {
        let docs = NSHomeDirectory() + "/Documents"
        let dir = docs + "/" + extraBackupRoot + "/" + name
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    static func extraMachineModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &value, &size, nil, 0) == 0 else { return nil }
        return value.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    static func extraIsFrozen(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_flags & UInt32(UF_IMMUTABLE)) != 0 || (st.st_mode & 0o222) == 0
    }

    @discardableResult
    static func extraSetFrozen(_ path: String, _ frozen: Bool) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        if frozen {
            _ = chmod(path, st.st_mode & ~0o222)
            var rc = chflags(path, UInt32(UF_IMMUTABLE))
            if rc != 0 {
                let fd = open(path, O_RDONLY | O_CLOEXEC)
                if fd >= 0 {
                    rc = fchflags(fd, UInt32(UF_IMMUTABLE))
                    close(fd)
                }
            }
            guard lstat(path, &st) == 0 else { return false }
            return (st.st_flags & UInt32(UF_IMMUTABLE)) != 0
        } else {
            var rc = chflags(path, 0)
            if rc != 0 {
                let fd = open(path, O_RDONLY | O_CLOEXEC)
                if fd >= 0 {
                    rc = fchflags(fd, UInt32(UF_IMMUTABLE))
                    close(fd)
                }
            }
            _ = chmod(path, (st.st_mode & 0o777) | 0o200)
            guard lstat(path, &st) == 0 else { return false }
            return (st.st_flags & UInt32(UF_IMMUTABLE)) == 0 && (st.st_mode & 0o222) != 0
        }
    }

    static func extraWritePreservingMode(_ data: Data, _ path: String) -> Bool {
        var st = stat()
        let had = lstat(path, &st) == 0
        if had && extraIsFrozen(path) {
            _ = extraSetFrozen(path, false)
            _ = lstat(path, &st)
        }
        var mode: mode_t = had ? (st.st_mode & 0o777) : 0o644
        if (mode & 0o222) == 0 { mode |= 0o200 }
        return writeDataAtomic(data, path, permissions: Int(mode))
    }
}

// MARK: - 哔哩哔哩（国内版 / 国际版）

extension ExtraAppsStore {
    static let biliEnabledKey = "dd.adaptive_layout.enabled"
    static let biliModelsKey = "adaptive_layout.ios_models"
    static let biliDefaultModel = "iPhone19,4"
    static let biliPinVersion = 999999
    static let biliPlistRel = "Library/Preferences/dd_core_data.plist"
    static let biliBackupName = "dd_core_data.glassbackup.plist"

    private static func biliPlistPath(_ container: String) -> String {
        return container + "/" + biliPlistRel
    }

    private static func biliBackupPath(_ container: String) -> String {
        return container + "/Library/Preferences/" + biliBackupName
    }

    private static func biliReadProd(_ data: Data) -> (plist: NSMutableDictionary, json: NSMutableDictionary, list: NSMutableArray, prodVersion: String?, jsonVersion: Any?)? {
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: &format),
              let root = obj as? NSMutableDictionary,
              let prodString = root["prod_data"] as? String,
              let jsonData = prodString.data(using: .utf8),
              let jsonObj = try? JSONSerialization.jsonObject(with: jsonData, options: [.mutableContainers]),
              let json = jsonObj as? NSMutableDictionary,
              let listObj = json["list"] as? NSMutableArray else { return nil }
        return (root, json, listObj, root["prod_version"] as? String, json["v"])
    }

    private static func biliEntry(_ entry: Any) -> NSMutableDictionary? {
        return (entry as? NSDictionary)?.mutableCopy() as? NSMutableDictionary
    }

    private static func biliState(_ data: Data, model: String) -> (parsed: Bool, enabled: Bool, modelOk: Bool) {
        guard let prod = biliReadProd(data) else { return (false, false, false) }
        var enabled = false
        var modelOk = false
        for item in prod.list {
            guard let e = item as? NSDictionary,
                  let name = e["n"] as? String,
                  let value = e["v"] as? String else { continue }
            if name == biliEnabledKey { enabled = value == "true" }
            if name == biliModelsKey,
               let arrData = value.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: arrData) as? [String] {
                modelOk = arr.contains(model)
            }
        }
        return (true, enabled, modelOk)
    }

    static func biliLocate() -> (container: String, bundleID: String)? {
        let targets: [(String, String, String)] = [
            ("tv.danmaku.bilianime", "liquidglasshelper.container.bili", "Library/Preferences/tv.danmaku.bilianime.plist"),
            ("com.bilibili.inter", "liquidglasshelper.container.biliintl", "Library/Preferences/com.bilibili.inter.plist"),
        ]
        for (bundleID, cacheKey, prefs) in targets {
            let groups = [["Library/Preferences/dd_core_data.plist", prefs]]
            if let container = WCAppContainerFind(cacheKey, groups, nil) {
                return (container, bundleID)
            }
        }
        return nil
    }

    static func biliProbe() -> ProbeResult {
        guard let container = biliLocate()?.container else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        guard let model = extraMachineModel() else {
            return ProbeResult(available: false, enabled: false, status: L("无法读取机型"))
        }
        guard let data = readData(biliPlistPath(container)) else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"),
                               detail: L("未找到 dd_core_data.plist，请先打开哔哩哔哩一次并完全退出"))
        }
        let state = biliState(data, model: model)
        guard state.parsed else {
            return ProbeResult(available: false, enabled: false, status: L("配置格式不兼容"),
                               detail: L("dd_core_data.plist 缺少 prod_data"))
        }
        let on = state.enabled && state.modelOk
        return ProbeResult(available: true, enabled: on, status: on ? L("已开启") : L("未开启"),
                           detail: L("prod_data %@，机型 %@", state.enabled ? L("已开") : L("未开"), state.modelOk ? L("已加入") : L("未加入")))
    }

    static func biliApply(_ enabled: Bool) throws {
        guard let container = biliLocate()?.container else {
            throw ExtraAppError.failed(L("未找到哔哩哔哩数据容器"))
        }
        guard let model = extraMachineModel() else {
            throw ExtraAppError.failed(L("无法读取设备机型"))
        }
        let plistPath = biliPlistPath(container)
        let backupPath = biliBackupPath(container)
        guard let original = readData(plistPath) else {
            throw ExtraAppError.failed(L("未找到 dd_core_data.plist，请先打开哔哩哔哩一次并完全退出"))
        }
        if !enabled {
            if extraIsFrozen(plistPath) { _ = extraSetFrozen(plistPath, false) }
            if let backup = readData(backupPath), backup.count > 0 {
                guard extraWritePreservingMode(backup, plistPath) else {
                    throw ExtraAppError.failed(L("还原哔哩哔哩原始配置失败"))
                }
                guard readData(plistPath) == backup else {
                    throw ExtraAppError.failed(L("还原后回读不一致"))
                }
                return
            }
            guard let prod = biliReadProd(original) else {
                throw ExtraAppError.failed(L("dd_core_data.plist 结构不兼容"))
            }
            var found = false
            for (idx, item) in prod.list.enumerated() {
                guard let e = biliEntry(item), (e["n"] as? String) == biliEnabledKey else { continue }
                e["v"] = "false"
                prod.list[idx] = e
                found = true
                break
            }
            if !found {
                prod.list.add(["n": biliEnabledKey, "v": "false", "pv": 42469] as NSDictionary)
            }
            guard let outJSON = try? JSONSerialization.data(withJSONObject: prod.json, options: [.sortedKeys]),
                  let outStr = String(data: outJSON, encoding: .utf8) else {
                throw ExtraAppError.failed(L("序列化关闭配置失败"))
            }
            prod.plist["prod_data"] = outStr
            guard let out = try? PropertyListSerialization.data(fromPropertyList: prod.plist, format: .binary, options: 0) else {
                throw ExtraAppError.failed(L("生成关闭配置失败"))
            }
            guard extraWritePreservingMode(out, plistPath) else {
                throw ExtraAppError.failed(L("写入关闭配置失败"))
            }
            let chk = biliState(out, model: model)
            guard chk.parsed, !chk.enabled else {
                _ = extraWritePreservingMode(original, plistPath)
                throw ExtraAppError.failed(L("关闭后回读校验失败，已恢复原配置"))
            }
            return
        }

        // 开启：首次备份原配置
        if !fileExists(backupPath) {
            _ = writeDataAtomic(original, backupPath)
        }
        guard let prod = biliReadProd(original) else {
            throw ExtraAppError.failed(L("dd_core_data.plist 结构不兼容"))
        }
        var hitIndex = -1
        var modelsIndex = -1
        for (idx, item) in prod.list.enumerated() {
            guard let e = item as? NSDictionary, let name = e["n"] as? String else { continue }
            if name == biliEnabledKey { hitIndex = idx }
            if name == biliModelsKey { modelsIndex = idx }
        }
        if hitIndex >= 0, let e = biliEntry(prod.list[hitIndex]) {
            e["v"] = "true"
            prod.list[hitIndex] = e
        } else {
            prod.list.add(["n": biliEnabledKey, "v": "true", "pv": 42469] as NSDictionary)
        }
        if modelsIndex < 0 {
            let initial = "[\"\(biliDefaultModel)\",\"\(model)\"]"
            prod.list.add(["n": biliModelsKey, "v": initial, "pv": 42469] as NSDictionary)
        } else if let e = biliEntry(prod.list[modelsIndex]) {
            let ms = e["v"] as? String ?? "[]"
            var models: [String] = []
            if let d = ms.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: d) as? [String] {
                models = arr
            } else {
                throw ExtraAppError.failed(L("adaptive_layout.ios_models 解析失败"))
            }
            if !models.contains(model) {
                models.append(model)
                guard let md = try? JSONSerialization.data(withJSONObject: models, options: []),
                      let mstr = String(data: md, encoding: .utf8) else {
                    throw ExtraAppError.failed(L("序列化机型白名单失败"))
                }
                e["v"] = mstr
                prod.list[modelsIndex] = e
            }
        }
        prod.json["v"] = NSNumber(value: biliPinVersion)
        prod.json["list"] = prod.list
        guard let outJSON = try? JSONSerialization.data(withJSONObject: prod.json, options: []),
              let outStr = String(data: outJSON, encoding: .utf8) else {
            throw ExtraAppError.failed(L("序列化 prod_data 失败"))
        }
        prod.plist["prod_data"] = outStr
        prod.plist["prod_version"] = "\(biliPinVersion)"
        guard let out = try? PropertyListSerialization.data(fromPropertyList: prod.plist, format: .binary, options: 0) else {
            throw ExtraAppError.failed(L("生成新配置失败"))
        }
        guard extraWritePreservingMode(out, plistPath) else {
            throw ExtraAppError.failed(L("写入配置失败"))
        }
        guard let readback = readData(plistPath) else {
            _ = extraWritePreservingMode(original, plistPath)
            throw ExtraAppError.failed(L("回读配置失败，已恢复原配置"))
        }
        let chk = biliState(readback, model: model)
        let versionOk = (try? biliReadProd(readback)).flatMap { prod in
            return prod.prodVersion == "\(biliPinVersion)"
                && (prod.jsonVersion as? NSNumber)?.intValue == biliPinVersion
        } ?? false
        guard chk.parsed, chk.enabled, chk.modelOk, versionOk else {
            _ = extraWritePreservingMode(original, plistPath)
            throw ExtraAppError.failed(L("回读校验失败，已恢复原配置"))
        }
    }
}

// MARK: - 大众点评

extension ExtraAppsStore {
    static let dpBundleID = "com.dianping.dpscope"
    static let dpCacheKey = "liquidglasshelper.container.dp"
    static let dpHaloRel = "Documents/com.cipstorage.archiver/public/dp_halo_config_storage/com.tumblr.TMDiskCache./Halo_cip_key_newparam"
    static let dpBackupName = "Halo_backup_original.bplist"
    static let dpBackupMeta = "backup_meta.plist"

    private static func dpKeyedValue(_ object: Any) -> UInt32? {
        let obj = object as AnyObject
        guard CFGetTypeID(obj as CFTypeRef) == cfUIDTypeID() else { return nil }
        return cfUIDValue(obj)
    }

    private static func dpSetKeyedValue(_ object: Any, _ value: UInt32) {
        let obj = object as AnyObject
        guard CFGetTypeID(obj as CFTypeRef) == cfUIDTypeID() else { return }
        let p = Unmanaged.passUnretained(obj).toOpaque().advanced(by: 16).assumingMemoryBound(to: UInt32.self)
        p.pointee = value
    }

    private static let cfUIDTypeFn: () -> UInt = {
        guard let handle = dlopen(nil, RTLD_LAZY),
              let sym = dlsym(handle, "_CFKeyedArchiverUIDGetTypeID") else { return { 0 } }
        typealias TypeFn = @convention(c) () -> UInt
        let fn = unsafeBitCast(sym, to: TypeFn.self)
        return { fn() }
    }()

    private static func cfUIDTypeID() -> UInt {
        return cfUIDTypeFn()
    }

    private static let cfUIDValueFn: (UnsafeRawPointer) -> UInt32 = {
        guard let handle = dlopen(nil, RTLD_LAZY),
              let sym = dlsym(handle, "_CFKeyedArchiverUIDGetValue") else { return { _ in 0 } }
        typealias ValueFn = @convention(c) (UnsafeRawPointer) -> UInt32
        return unsafeBitCast(sym, to: ValueFn.self)
    }()

    private static func cfUIDValue(_ obj: AnyObject) -> UInt32 {
        return cfUIDValueFn(Unmanaged.passUnretained(obj).toOpaque())
    }

    private static func dpBool(_ object: Any?) -> Bool? {
        guard let object else { return nil }
        let obj = object as AnyObject
        guard CFGetTypeID(obj as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return (obj as? NSNumber)?.boolValue
    }

    private static func dpFindHalo(_ container: String) -> String? {
        let path = container + "/" + dpHaloRel
        var st = stat()
        guard lstat(path, &st) == 0, st.st_size > 0 else { return nil }
        return path
    }

    /// 只读解析 Halo 配置里的 enable_home_liquid_tabbar（无法解析返回 nil）。
    static func dpHaloEnabled(_ data: Data) -> Bool? {
        guard !data.isEmpty,
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainers], format: nil),
              let root = obj as? NSDictionary,
              let objs = root["$objects"] as? NSArray else { return nil }
        let n = objs.count
        for i in 0..<n {
            guard let o = objs[i] as? NSDictionary,
                  let ks = o["NS.keys"] as? NSArray,
                  let vs = o["NS.objects"] as? NSArray, ks.count == vs.count else { continue }
            for j in 0..<ks.count {
                guard let ki = dpKeyedValue(ks[j]), Int(ki) < n,
                      let k = objs[Int(ki)] as? String, k == "enable_home_liquid_tabbar" else { continue }
                guard let vi = dpKeyedValue(vs[j]), Int(vi) < n,
                      let vobj = objs[Int(vi)] as? NSDictionary,
                      let vks = vobj["NS.keys"] as? NSArray,
                      let vvs = vobj["NS.objects"] as? NSArray, vks.count == 1, vvs.count == 1,
                      let vki = dpKeyedValue(vks[0]), Int(vki) < n,
                      let vk = objs[Int(vki)] as? String, vk == "val",
                      let cur = dpKeyedValue(vvs[0]), Int(cur) < n else { continue }
                return dpBool(objs[Int(cur)])
            }
        }
        return nil
    }

    private static func dpPatchHalo(_ original: Data, want: Bool) -> Data? {
        guard let obj = try? PropertyListSerialization.propertyList(from: original, options: [.mutableContainers], format: nil),
              let root = obj as? NSMutableDictionary,
              let objs = root["$objects"] as? NSMutableArray,
              objs.count >= 10 else { return nil }
        let n = objs.count
        var trueIdx = -1
        var falseIdx = -1
        for i in 0..<n {
            let o = objs[i]
            if trueIdx < 0, dpBool(o) == true { trueIdx = i }
            if falseIdx < 0, dpBool(o) == false { falseIdx = i }
            if trueIdx >= 0 && falseIdx >= 0 { break }
        }
        guard trueIdx >= 0, falseIdx >= 0 else { return nil }
        let target = want ? UInt32(trueIdx) : UInt32(falseIdx)
        var patched = false
        for i in 0..<n where !patched {
            guard let o = objs[i] as? NSDictionary,
                  let ks = o["NS.keys"] as? NSArray,
                  let vs = o["NS.objects"] as? NSArray, ks.count == vs.count else { continue }
            for j in 0..<ks.count {
                guard let ki = dpKeyedValue(ks[j]), Int(ki) < n,
                      let k = objs[Int(ki)] as? String, k == "enable_home_liquid_tabbar" else { continue }
                guard let vi = dpKeyedValue(vs[j]), Int(vi) < n,
                      let vobj = objs[Int(vi)] as? NSDictionary,
                      let vks = vobj["NS.keys"] as? NSArray,
                      let vvs = vobj["NS.objects"] as? NSArray, vks.count == 1, vvs.count == 1,
                      let vki = dpKeyedValue(vks[0]), Int(vki) < n,
                      let vk = objs[Int(vki)] as? String, vk == "val",
                      let cur = dpKeyedValue(vvs[0]), Int(cur) < n else { continue }
                if Int(cur) == trueIdx || Int(cur) == falseIdx {
                    if Int(cur) != Int(target) {
                        dpSetKeyedValue(vvs[0], target)
                    }
                    patched = true
                    break
                }
            }
        }
        guard patched else { return nil }
        guard let out = try? PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0),
              out.count > 0 else { return nil }
        return out
    }

    static func dpProbe() -> ProbeResult {
        guard let container = WCAppContainerFind(dpCacheKey, [["Library/Preferences/com.dianping.dpscope.plist", dpHaloRel]], nil) else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        guard let path = dpFindHalo(container), let data = readData(path) else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"),
                               detail: L("未找到 Halo 配置文件，请先打开大众点评一次并完全退出"))
        }
        guard let val = dpHaloEnabled(data) else {
            return ProbeResult(available: false, enabled: false, status: L("配置格式不兼容"),
                               detail: L("未能识别 Halo 配置项"))
        }
        let frozen = extraIsFrozen(path)
        return ProbeResult(available: true, enabled: val, status: val ? L("已开启") : L("未开启"),
                           detail: val ? (frozen ? L("已写入并冻结") : L("已写入")) : L("Halo 首页底栏"))
    }

    static func dpApply(_ enabled: Bool) throws {
        guard let container = WCAppContainerFind(dpCacheKey, [["Library/Preferences/com.dianping.dpscope.plist", dpHaloRel]], nil) else {
            throw ExtraAppError.failed(L("未找到大众点评数据容器"))
        }
        guard let target = dpFindHalo(container) else {
            throw ExtraAppError.failed(L("未找到 Halo 配置文件，请先打开大众点评一次并完全退出"))
        }
        let backupDir = extraBackupDir("DP")
        let backupPath = backupDir + "/" + dpBackupName
        let metaPath = backupDir + "/" + dpBackupMeta
        if extraIsFrozen(target) { _ = extraSetFrozen(target, false) }
        guard let original = readData(target) else {
            throw ExtraAppError.failed(L("读取 Halo 配置文件失败"))
        }

        if enabled {
            if !fileExists(backupPath) {
                guard writeDataAtomic(original, backupPath) else {
                    throw ExtraAppError.failed(L("备份 Halo 原始配置失败"))
                }
                let meta: [String: Any] = ["target": target, "backupDate": Date()]
                if let md = try? PropertyListSerialization.data(fromPropertyList: meta, format: .binary, options: 0) {
                    _ = writeDataAtomic(md, metaPath)
                }
            }
            guard let patched = dpPatchHalo(original, want: true) else {
                throw ExtraAppError.failed(L("Halo 配置结构不匹配，未修改"))
            }
            guard extraWritePreservingMode(patched, target) else {
                throw ExtraAppError.failed(L("写入 Halo 配置失败"))
            }
            guard let after = readData(target), after == patched else {
                _ = extraWritePreservingMode(original, target)
                throw ExtraAppError.failed(L("回读校验失败，已恢复原文件"))
            }
            guard extraSetFrozen(target, true) else {
                throw ExtraAppError.failed(L("写入成功但冻结失败"))
            }
            return
        }

        // 关闭
        if let backup = readData(backupPath), backup.count > 0 {
            guard extraWritePreservingMode(backup, target) else {
                throw ExtraAppError.failed(L("还原 Halo 配置失败"))
            }
            guard readData(target) == backup else {
                throw ExtraAppError.failed(L("还原后回读不一致"))
            }
            return
        }
        guard let off = dpPatchHalo(original, want: false) else {
            throw ExtraAppError.failed(L("Halo 配置结构不匹配，未能关闭"))
        }
        guard extraWritePreservingMode(off, target) else {
            throw ExtraAppError.failed(L("写入关闭配置失败"))
        }
        guard let after = readData(target), dpHaloEnabled(after) == false else {
            _ = extraWritePreservingMode(original, target)
            throw ExtraAppError.failed(L("关闭后回读校验失败"))
        }
    }
}

// MARK: - TikTok

extension ExtraAppsStore {
    static let tiktokBundleID = "com.zhiliaoapp.musically"
    static let tiktokCacheKey = "liquidglasshelper.container.tiktok"
    static let tiktokMarkers = [["Library/Preferences/com.zhiliaoapp.musically.plist"]]
    static let tiktokDomain = "com.aweme.AWEStorage.foundation"
    static let tiktokRows = [
        "com.aweme.abtestManager.persistDataKey",
        "aweme.snssdk.com.v1.settings",
        "com.aweme.TTKLibraCommonManager.groupData",
        "com.aweme.abtestManager.persistDataKey.launcing",
    ]
    static let tiktokKeys = [
        "ttk_tabbar_liquid_glass_enabled",
        "ttk_tabbar_non_fullscreen_liquid_glass_enabled",
        "ttk_tabbar_fold_screen_liquid_glass_enabled",
        "ttk_tabbar_liquid_glass_deferred_page_switch_enabled",
        "ttk_tabbar_liquid_glass_fix",
        "ttk_tabbar_liquid_glass_plus_button_size_fix",
        "ttk_tabbar_liquid_glass_launch_opt",
        "uses_liquid_glass_tabbar",
        "is_liquid_glass_tabbar",
        "is_liquid_glass_tab_bar_allowed",
        "tux_liquid_glass_enabled",
        "enable_big_card_liquid_glass",
        "feed_standard_button_enable_liquid_glass",
        "feed_tag_liquid_glass_enabled",
        "inbox_liquid_glass_loadmore_inset_fix",
        "ec_mix_mall_liquid_glass_enabled",
        "ec_pdp_store_v2_enable_liquid_glass",
        "live_ec_prompt_card_liquid_glass",
        "result_liquid_glass_enabled",
        "social_iap_liquid_glass_enable",
        "social_iap_liquid_glass_interactive_enable",
        "story_fix_viewerlist_relation_button_liquid_glass",
        "story_guide_card_like_liquid_glass",
        "story_liquid_glass_image_bottom_blur",
        "story_liquid_glass_video_bottom_placeholder",
        "studio_music_detail_bottom_button_liquid_glass",
        "studio_text_editor_adapt_liquid_glass",
        "ug_feed_card_liquid_glass_enable",
        "should_survey_use_liquid_glass",
        "enable_liquid_glass_smaller_450",
    ]
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func tiktokDBPath(_ container: String) -> String {
        return container + "/Library/AWEStorage/UnifyStorage.sqlite"
    }

    private static func tiktokBackupDir() -> String {
        return extraBackupDir("TikTok")
    }

    private static func tiktokBackupPath(_ key: String) -> String {
        return tiktokBackupDir() + "/" + key + ".orig"
    }

    private static func tiktokOpenDB(_ path: String, readOnly: Bool) -> OpaquePointer? {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(db, 3000)
        return db
    }

    private static func tiktokReadRow(_ db: OpaquePointer, _ key: String) -> Data? {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, "SELECT DATA FROM UNIFYTABLE WHERE DOMAIN=?1 AND KEY=?2", -1, &st, nil) == SQLITE_OK,
              let st else { return nil }
        sqlite3_bind_text(st, 1, tiktokDomain, -1, sqliteTransient)
        sqlite3_bind_text(st, 2, key, -1, sqliteTransient)
        guard sqlite3_step(st) == SQLITE_ROW else { return nil }
        let n = Int(sqlite3_column_bytes(st, 0))
        guard n > 0, let blob = sqlite3_column_blob(st, 0) else { return nil }
        return Data(bytes: blob, count: n)
    }

    private static func tiktokWriteRow(_ db: OpaquePointer, _ key: String, _ data: Data) -> Bool {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, "UPDATE UNIFYTABLE SET DATA=?1 WHERE DOMAIN=?2 AND KEY=?3", -1, &st, nil) == SQLITE_OK,
              let st else { return false }
        let rc = data.withUnsafeBytes { raw -> Int32 in
            sqlite3_bind_blob(st, 1, raw.baseAddress, Int32(data.count), sqliteTransient)
            sqlite3_bind_text(st, 2, tiktokDomain, -1, sqliteTransient)
            sqlite3_bind_text(st, 3, key, -1, sqliteTransient)
            return sqlite3_step(st)
        }
        return rc == SQLITE_DONE && sqlite3_changes(db) > 0
    }

    /// ttzip（5 字节魔数 + 1 字节版本）+ zstd 压缩块 → 原始 bplist。
    private static func tiktokDecompress(_ data: Data) -> Data? {
        let magic = Data("ttzip".utf8)
        guard data.count > 8, data.prefix(5) == magic else { return nil }
        let frame = data.subdata(in: 6..<data.count)
        let size = frame.withUnsafeBytes { raw -> UInt64 in
            guard let base = raw.baseAddress else { return 0 }
            return ZSTD_getFrameContentSize(base, raw.count)
        }
        guard size > 16, size < 128 * 1024 * 1024 else { return nil }
        var out = Data(count: Int(size))
        let result = out.withUnsafeMutableBytes { dst -> Int in
            frame.withUnsafeBytes { src -> Int in
                guard let d = dst.baseAddress, let s = src.baseAddress else { return -1 }
                return ZSTD_decompress(d, dst.count, s, src.count)
            }
        }
        guard result == Int(size), ZSTD_isError(result) == 0 else { return nil }
        return out
    }

    private static func tiktokToPlist(_ data: Data) -> Data? {
        if data.starts(with: Data("bplist00".utf8)) { return data }
        if data.starts(with: Data("ttzip".utf8)) { return tiktokDecompress(data) }
        return nil
    }

    private static func tiktokBool(_ value: Any?) -> Bool {
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String {
            let l = s.lowercased()
            return l == "true" || l == "1" || l == "yes"
        }
        return false
    }

    private static func tiktokUnarchive(_ plist: Data) -> NSDictionary? {
        guard let obj = try? NSKeyedUnarchiver.unarchiveTopLevelObjectWithData(plist) else { return nil }
        return obj as? NSDictionary
    }

    /// 判断 AB 数据块是否已开启液态玻璃。
    private static func tiktokEnabled(_ data: Data) -> Bool? {
        guard let plist = tiktokToPlist(data), let dict = tiktokUnarchive(plist) else { return nil }
        return tiktokBool(dict["ttk_tabbar_liquid_glass_enabled"])
    }

    /// 给 AB 数据块写入 30 个液态玻璃实验键（保持原始数据内容，只增改这些键）。
    private static func tiktokPatchBlock(_ data: Data, enabled: Bool) -> Data? {
        guard let plist = tiktokToPlist(data), let dict = tiktokUnarchive(plist) else { return nil }
        let m = NSMutableDictionary(dictionary: dict)
        if enabled {
            for key in tiktokKeys { m[key] = NSNumber(value: true) }
        } else {
            for key in tiktokKeys { m.removeObject(forKey: key) }
        }
        guard let out = try? NSKeyedArchiver.archivedData(withRootObject: NSDictionary(dictionary: m),
                                                          requiringSecureCoding: false),
              out.count > 16 else { return nil }
        return out
    }

    private static func tiktokTriggers(_ db: OpaquePointer, create: Bool) -> Bool {
        let keys = tiktokRows.map { "'\($0)'" }.joined(separator: ",")
        let whenNew = "NEW.DOMAIN='\(tiktokDomain)' AND NEW.KEY IN (\(keys))"
        let whenOld = "OLD.DOMAIN='\(tiktokDomain)' AND OLD.KEY IN (\(keys))"
        if create {
            let sqls = [
                "CREATE TRIGGER IF NOT EXISTS lg_lock_ins BEFORE INSERT ON UNIFYTABLE WHEN \(whenNew) BEGIN SELECT RAISE(IGNORE); END",
                "CREATE TRIGGER IF NOT EXISTS lg_lock_upd BEFORE UPDATE ON UNIFYTABLE WHEN \(whenOld) BEGIN SELECT RAISE(IGNORE); END",
                "CREATE TRIGGER IF NOT EXISTS lg_lock_del BEFORE DELETE ON UNIFYTABLE WHEN \(whenOld) BEGIN SELECT RAISE(IGNORE); END",
            ]
            for sql in sqls where sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK { return false }
            return true
        }
        var ok = true
        for name in ["lg_lock_ins", "lg_lock_upd", "lg_lock_del"] {
            if sqlite3_exec(db, "DROP TRIGGER IF EXISTS \(name)", nil, nil, nil) != SQLITE_OK { ok = false }
        }
        return ok
    }

    static func tiktokProbe() -> ProbeResult {
        guard let container = WCAppContainerFind(tiktokCacheKey, tiktokMarkers, nil) else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        guard let db = tiktokOpenDB(tiktokDBPath(container), readOnly: true) else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"),
                               detail: L("未找到 TikTok 设置数据库，请先打开 TikTok 一次并完全退出"))
        }
        defer { sqlite3_close(db) }
        guard let data = tiktokReadRow(db, "com.aweme.abtestManager.persistDataKey"),
              let enabled = tiktokEnabled(data) else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"),
                               detail: L("未找到 TikTok 实验配置"))
        }
        return ProbeResult(available: true, enabled: enabled, status: enabled ? L("已开启") : L("未开启"),
                           detail: enabled ? L("底栏玻璃实验已写入并锁定") : L("TikTok AB 实验"))
    }

    static func tiktokApply(_ enabled: Bool) throws {
        guard let container = WCAppContainerFind(tiktokCacheKey, tiktokMarkers, nil) else {
            throw ExtraAppError.failed(L("未找到 TikTok 数据容器"))
        }
        let dbPath = tiktokDBPath(container)
        guard fileExists(dbPath), let db = tiktokOpenDB(dbPath, readOnly: false) else {
            throw ExtraAppError.failed(L("未找到 TikTok 设置数据库，请先打开 TikTok 一次并完全退出"))
        }
        defer { sqlite3_close(db) }

        if !enabled {
            _ = tiktokTriggers(db, create: false)
            for key in tiktokRows {
                let backupPath = tiktokBackupPath(key)
                if let backup = readData(backupPath), backup.count > 16 {
                    _ = tiktokWriteRow(db, key, backup)
                } else if let current = tiktokReadRow(db, key), let off = tiktokPatchBlock(current, enabled: false) {
                    _ = tiktokWriteRow(db, key, off)
                }
            }
            sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
            for key in tiktokRows { try? FileManager.default.removeItem(atPath: tiktokBackupPath(key)) }
            return
        }

        // 先备份原始行（首次），再写入实验键。
        var patched: [(String, Data, Data)] = []
        for key in tiktokRows {
            guard let current = tiktokReadRow(db, key) else { continue }
            let backupPath = tiktokBackupPath(key)
            if !fileExists(backupPath) {
                guard writeDataAtomic(current, backupPath) else {
                    throw ExtraAppError.failed(L("备份 TikTok 实验配置失败"))
                }
            }
            guard let target = tiktokPatchBlock(current, enabled: true) else {
                continue
            }
            patched.append((key, current, target))
        }
        guard !patched.isEmpty else {
            throw ExtraAppError.failed(L("未找到可写入的 TikTok 实验配置"))
        }
        var written: [(String, Data)] = []
        do {
            for (key, original, target) in patched {
                guard tiktokWriteRow(db, key, target) else {
                    throw ExtraAppError.failed(L("写入 TikTok 实验配置失败：%@", key))
                }
                written.append((key, original))
                guard let back = tiktokReadRow(db, key), tiktokEnabled(back) == true else {
                    throw ExtraAppError.failed(L("TikTok 实验配置回读校验失败：%@", key))
                }
            }
            guard tiktokTriggers(db, create: true) else {
                throw ExtraAppError.failed(L("锁定 TikTok 实验配置失败"))
            }
            sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        } catch {
            // 回滚已写入的行并移除锁
            _ = tiktokTriggers(db, create: false)
            for (key, original) in written { _ = tiktokWriteRow(db, key, original) }
            for key in tiktokRows { try? FileManager.default.removeItem(atPath: tiktokBackupPath(key)) }
            throw error
        }
    }
}
