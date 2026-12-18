//
//  XHS.swift
//  小红书液态玻璃本地配置：JSON 快照 + MMKV + 机型识别名单。
//  页面方案参考 RedGlassSwitch phone-profile（GPL-3.0）。
//

import Foundation
#if canImport(Darwin)
import Darwin
#endif

private enum XHSError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

extension ExtraAppsStore {
    static let xhsModelKey = "ios_device_foldable_arr"
    static let xhsCacheKey = "ios_device_foldable_use_once"
    private static let xhsRepresentationRelative = "Documents/XYStorageCoreRoot/Infra/storage.infra.configCenter/Files/storage.infra.configCenter.representation"
    private static let xhsSpecialRelative = "Documents/XYStorageCoreRoot/Infra/storage.infra.configCenter/KVPairs/specialCharacter"

    static let xhsProfile: [String: Bool] = [
        "ios_applet_liquid_glass_adapter": true,
        "ios_base_vc_liquid_glass_adapter_enable": false,
        "ios_bcim_duo_glass_enable": true,
        "ios_board_profile_liquid_glass_adapter_0730": true,
        "ios_cmt_feedback_panel_duo_liquid_glass_enable": false,
        "ios_comment_at_vc_adapt_liquid_glass": false,
        "ios_con_profile_private_notes_liquid_glass_adapter": true,
        "ios_dots_liquid_glass_enabled": true,
        "ios_follow_requests_adapt_liquid_glass": true,
        "ios_hybrid_liquid_glass_adapt_enable": true,
        "ios_im_duo_glass_viewport_reentrancy_fix": true,
        "ios_im_duo_input_glass_enable": true,
        "ios_interact_follow_adapt_liquid_glass": false,
        "ios_like_and_collect_adapt_liquid_glass": false,
        "ios_liquid_glass_enable": true,
        "ios_live_enable_liquid_glass_opt": true,
        "ios_live_liquid_glass_adapt_enable": true,
        "ios_live_push_bottom_glass_duo": true,
        "ios_live_vod_slide_liquid_glass_opt": true,
        "ios_message_box_comment_adapt_liquid_glass": true,
        "ios_message_center_disable_liquid_glass": false,
        "ios_note_duo_layout_v2_enable": false,
        "ios_note_duo_toolbar_background_layout_fix_enable": false,
        "ios_note_duo_toolbar_share_capsule_enable": false,
        "ios_note_liquid_glass_adapter_enable": false,
        "ios_relation_following_batch_manage_adapt_liquid_glass": true,
        "ios_relation_vc_adapt_liquid_glass": true,
        "ios_social_liquid_glass_disable_glass_navbar_button": false,
        "ios_social_liquid_glass_fix_create_group_uiswitch_size": true,
        "ios_social_liquid_glass_fix_transparent_keyboard": true,
        "ios_tabbar_adapt_liquid_glass": true,
        "ios_vf_duo_glass_background_style_enable": false,
        "ios_vf_duo_glass_cancel_exit_fix_enable": false,
        "ios_xyqrcode_adapt_liquid_glass": true,
        "ios_search_duo_adapt_enabled": false,
        "ios_search_pre_resizable_ui_enabled": false,
        "ios_video_feed_foldable_enable": false,
        "ios_video_detail_foldable_enable": false,
        "ios_vf_foldable_enable": false,
        "ios_live_rn_container_duo_adapt_enable": false,
        "ios_live_duo_play_control_adapt_enable": false,
        "ios_live_enable_iphone_duo_gift_opti": false,
        "ios_live_duo_landscape_gift_adapt": false,
        "ios_live_prep_close_btn_duo_size": false,
        "ios_live_prep_duo_trait_change_relayout": false,
        "ios_live_push_share_btn_duo_relayout": false,
        "ios_live_push_close_btn_left_duo": false,
        "ios_live_duo_bottom_bar_item_filter_enable": false,
        "ios_live_duo_bottom_bar_comment_width_adapt_enable": false,
        "ios_live_duo_bottom_bar_spacing_adapt_enable": false,
        "ios_live_shopping_iphone_duo_switch": false,
        "ios_live_enable_fix_top_safe_area": false,
        "ios_live_enable_fix_top_safe_area_v2": false,
        "ios_live_enable_fullscreen_status_bar": false,
        "ios_live_duo_status_bar_safe_area_inset_enable": false,
        "ios_live_duo_loop_banner_status_bar_adapt_enable": false,
        "ios_live_safe_current_window_scene": false,
    ]

    private static let xhsDeviceNames: [String: String] = [
        "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro",
        "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE 2",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,6": "iPhone SE 3rd",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone18,3": "iPhone 17",
        "iPhone18,4": "iPhone 17 Air",
        "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone19,2": "iPhone 18 Pro",
        "iPhone19,3": "iPhone 18 Pro Max",
        "iPhone19,7": "iPhone 18 Pro Max",
    ]

    private static let xhsLiquidMarkerRelative = "Library/Preferences/com.zhosix.xhsliquid.plist"
    private static let xhsLegacyBypassMarkerRelative = "Library/Preferences/com.zhosix.xhsbypass.plist"

    private struct XHSPaths {
        let container: String
        let json: String
        let mmkv: String
        let crc: String
        let patched: Bool
        let pluginPatched: Bool
        let pluginMarkerPresent: Bool
        let pluginPatchedCount: Int
        let pluginExpectedCount: Int
    }

    private static func xhsPaths() -> XHSPaths? {
        // 仅识别官方小红书或注入了 XHSLiquid 插件的变体（按插件标记定位，不针对特定克隆包名）。
        let groups: [[String]] = [
            [xhsLiquidMarkerRelative, xhsRepresentationRelative],
            [xhsLegacyBypassMarkerRelative, xhsRepresentationRelative],
            ["Library/Preferences/com.xingin.discover.plist", xhsRepresentationRelative],
        ]
        guard let container = WCAppContainerFind("liquidglasshelper.container.xhs.v4", groups, nil) else {
            return nil
        }
        let json = container + "/" + xhsRepresentationRelative
        let special = container + "/" + xhsSpecialRelative
        let known = special + "/c79ecfc23ec6bfdefa17a0faa8d3e7aa"
        var pluginMarkerPresent = false
        var pluginComplete = false
        var pluginPatchedCount = 0
        var pluginExpectedCount = 0
        let markerPath = [xhsLiquidMarkerRelative, xhsLegacyBypassMarkerRelative]
            .map { container + "/" + $0 }
            .first { xhsFileExists($0) } ?? (container + "/" + xhsLiquidMarkerRelative)
        if let markerData = xhsReadFile(markerPath),
           let marker = try? PropertyListSerialization.propertyList(
               from: markerData, options: [], format: nil
           ) as? [String: Any] {
            pluginMarkerPresent = true
            pluginPatchedCount = (marker["patched"] as? NSNumber)?.intValue ?? 0
            pluginExpectedCount = (marker["expected"] as? NSNumber)?.intValue ?? 0
            let complete = (marker["complete"] as? NSNumber)?.boolValue ?? false
            pluginComplete = complete && pluginExpectedCount > 0 &&
                pluginPatchedCount == pluginExpectedCount
        }
        let patched = pluginComplete
        var mmkv = known
        if !(xhsFileExists(known) && xhsFileExists(known + ".crc")) {
            if let items = try? FileManager.default.contentsOfDirectory(atPath: special),
               let name = items.sorted().first(where: {
                   !$0.hasSuffix(".crc") &&
                   xhsFileExists(special + "/" + $0) &&
                   xhsFileExists(special + "/" + $0 + ".crc")
               }) {
                mmkv = special + "/" + name
            }
        }
        return XHSPaths(container: container, json: json, mmkv: mmkv,
                        crc: mmkv + ".crc", patched: patched,
                        pluginPatched: pluginComplete,
                        pluginMarkerPresent: pluginMarkerPresent,
                        pluginPatchedCount: pluginPatchedCount,
                        pluginExpectedCount: pluginExpectedCount)
    }

    static func xhsCanApply() -> Bool {
        guard let paths = xhsPaths() else { return false }
        return paths.patched || xhsSystemSupported()
    }

    static func xhsSystemSupported() -> Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 1)
    }

    private static func xhsFileExists(_ path: String) -> Bool {
        return FileManager.default.fileExists(atPath: path)
    }

    private static func xhsReadFile(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                close(fd)
                return nil
            }
            if n == 0 { break }
            data.append(buffer, count: n)
        }
        close(fd)
        return data
    }

    private static func xhsWriteFile(_ data: Data, to path: String) -> Bool {
        let fd = open(path, O_WRONLY | O_TRUNC | O_CLOEXEC)
        guard fd >= 0 else { return false }
        var ok = true
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                ok = false
                return
            }
            var remaining = data.count
            var offset = 0
            while remaining > 0 {
                let written = write(fd, base + offset, remaining)
                if written <= 0 {
                    if errno == EINTR { continue }
                    ok = false
                    break
                }
                offset += written
                remaining -= written
            }
        }
        if ok { fsync(fd) }
        close(fd)
        return ok
    }

    private static func xhsFlagsLocked(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_flags & UInt32(UF_IMMUTABLE)) != 0
    }

    private static func xhsSetLock(_ path: String, locked: Bool) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        var flags = st.st_flags
        if locked {
            flags |= UInt32(UF_IMMUTABLE)
        } else {
            flags &= ~UInt32(UF_IMMUTABLE)
        }
        _ = chflags(path, flags)
    }

    private static func xhsMachineModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &value, &size, nil, 0) == 0 else { return nil }
        return value.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    private static func xhsRewriteText(_ text: String, booleans: [String: Bool]) throws -> String {
        let result = NSMutableString(string: text)
        var missing: [String] = []
        for key in booleans.keys.sorted() {
            let on = booleans[key] ?? false
            let escaped = NSRegularExpression.escapedPattern(for: key)
            let pattern = "\"\(escaped)\"\\s*:\\s*(true|false)"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = regex.rangeOfFirstMatch(in: result as String, options: [],
                                                range: NSRange(location: 0, length: result.length))
            if range.location != NSNotFound {
                result.replaceCharacters(in: range, with: "\"\(key)\":\(on ? "true" : "false")")
            } else {
                missing.append(key)
            }
        }
        if !missing.isEmpty {
            let brace = (result as String as NSString).range(of: "}", options: .backwards)
            guard brace.location != NSNotFound else {
                throw XHSError.failed(L("小红书配置 JSON 结构异常"))
            }
            let addition = missing.map { ",\"\($0)\":\(booleans[$0] == true ? "true" : "false")" }.joined()
            result.insert(addition, at: brace.location)
        }
        let output = result as String
        guard let data = output.data(using: .utf8),
              let check = try? JSONSerialization.jsonObject(with: data),
              check is NSDictionary else {
            throw XHSError.failed(L("小红书配置改写后不是合法 JSON"))
        }
        return output
    }

    private static func xhsTeardownUnsupportedConfig() {
        guard let paths = xhsPaths(), !paths.patched,
              let data = xhsReadFile(paths.json),
              let text = String(data: data, encoding: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else { return }
        let mainOn = (obj["ios_liquid_glass_enable"] as? NSNumber)?.boolValue ?? false
        guard mainOn || xhsFlagsLocked(paths.json) else { return }
        let booleans = Dictionary(uniqueKeysWithValues: xhsProfile.keys.map { ($0, false) })
        guard let updated = try? xhsRewriteText(text, booleans: booleans),
              let output = updated.data(using: .utf8) else { return }
        let wasLocked = xhsFlagsLocked(paths.json)
        if wasLocked { xhsSetLock(paths.json, locked: false) }
        if xhsWriteFile(output, to: paths.json), wasLocked == false {
            // 清理后保持解锁，避免残留不可变标记阻碍下次写入。
        }
    }

    static func xhsProbe() -> ProbeResult {
        guard let paths = xhsPaths() else {
            if !xhsSystemSupported() {
                return ProbeResult(available: false, enabled: false, status: L("需 iOS 27.1+"),
                                   detail: L("官方小红书 9.58+ 首页/底栏液态玻璃要求 iOS 27.1 及以上。"))
            }
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        if !paths.patched && !xhsSystemSupported() {
            xhsTeardownUnsupportedConfig()
            if paths.pluginMarkerPresent {
                return ProbeResult(available: false, enabled: false, status: L("插件未适配"),
                                   detail: L("检测到小红书绕过插件，但特征码仅命中 %@；请更新插件特征码。", "\(paths.pluginPatchedCount)/\(paths.pluginExpectedCount)"))
            }
            return ProbeResult(available: false, enabled: false, status: L("需 iOS 27.1+"),
                               detail: L("官方小红书 9.58+ 首页/底栏液态玻璃要求 iOS 27.1 及以上；注入小红书绕过插件后可在本系统开启。"))
        }
        guard let data = xhsReadFile(paths.json),
              let obj = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        let enabled = (obj["ios_liquid_glass_enable"] as? NSNumber)?.boolValue ?? false
        var detail = L("配置快照 %@ 项", "\(obj.count)")
        if let kv = xhsReadFile(paths.mmkv), let crc = xhsReadFile(paths.crc) {
            if let map = try? XHSConfigCodec.decodeMMKV(kv, crc: crc) {
                var modelCount = 0
                if let archive = map[xhsModelKey],
                   let models = try? XHSConfigCodec.modelArray(fromArchive: archive) {
                    modelCount = models.count
                }
                detail += L(" · MMKV %@ 项 · 机型 %@ 项", "\(map.count)", "\(modelCount)")
            } else {
                detail += L(" · MMKV 校验失败")
            }
        } else {
            detail += L(" · 未找到 MMKV")
        }
        if paths.pluginPatched {
            detail += L(" · 已识别绕过插件 %@", "\(paths.pluginPatchedCount)/\(paths.pluginExpectedCount)")
        }
        return ProbeResult(available: true, enabled: enabled,
                           status: enabled ? L("已开启") : L("未开启"), detail: detail)
    }

    static func xhsApply(_ enabled: Bool) throws {
        guard let paths = xhsPaths() else {
            throw XHSError.failed(L("未找到小红书配置目录"))
        }
        guard paths.patched || xhsSystemSupported() else {
            throw XHSError.failed(L("官方小红书液态玻璃要求 iOS 27.1 及以上，当前系统无法生效。"))
        }
        guard let originalJSON = xhsReadFile(paths.json),
              let originalKV = xhsReadFile(paths.mmkv),
              let originalCRC = xhsReadFile(paths.crc) else {
            throw XHSError.failed(L("未找到小红书配置快照或 MMKV 文件"))
        }
        guard let jsonObject = try JSONSerialization.jsonObject(with: originalJSON) as? [String: Any] else {
            throw XHSError.failed(L("小红书配置 JSON 结构异常"))
        }
        var json = jsonObject
        var map = try XHSConfigCodec.decodeMMKV(originalKV, crc: originalCRC)

        guard let machine = xhsMachineModel() else {
            throw XHSError.failed(L("无法读取本机硬件型号"))
        }
        guard let modelName = xhsDeviceNames[machine] else {
            throw XHSError.failed(L("尚未确认此硬件在小红书中的机型名称映射（%@）", machine))
        }

        let jsonModels = (json[xhsModelKey] as? [Any])?.compactMap { $0 as? String } ?? []
        let kvModels: [String]
        if let archive = map[xhsModelKey] {
            kvModels = try XHSConfigCodec.modelArray(fromArchive: archive)
        } else {
            kvModels = []
        }
        var models: [String] = []
        var seen = Set<String>()
        for model in jsonModels + kvModels + [machine, modelName] where seen.insert(model).inserted {
            models.append(model)
        }
        if !enabled {
            models.removeAll { $0 == machine || $0 == modelName }
        }
        guard models.count <= 64 else {
            throw XHSError.failed(L("小红书机型识别名单过长"))
        }

        for (key, profileValue) in xhsProfile {
            let on = enabled ? profileValue : false
            json[key] = on
            map[key] = Data([on ? 1 : 0])
        }
        json[xhsModelKey] = models
        json[xhsCacheKey] = enabled
        map[xhsModelKey] = try XHSConfigCodec.archiveModelArray(models)
        map[xhsCacheKey] = Data([enabled ? 1 : 0])

        let outputJSON: Data
        do {
            outputJSON = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        } catch {
            throw XHSError.failed(L("小红书配置编码失败：%@", error.localizedDescription))
        }
        let encoded = try XHSConfigCodec.encodeMMKV(map, oldData: originalKV, oldCRC: originalCRC)
        guard encoded.count == 2 else {
            throw XHSError.failed(L("MMKV 编码结果异常"))
        }
        let outputKV = encoded[0]
        let outputCRC = encoded[1]
        let wasLocked = xhsFlagsLocked(paths.json)
        if wasLocked { xhsSetLock(paths.json, locked: false) }
        func rollback() {
            _ = xhsWriteFile(originalJSON, to: paths.json)
            _ = xhsWriteFile(originalKV, to: paths.mmkv)
            _ = xhsWriteFile(originalCRC, to: paths.crc)
            if wasLocked { xhsSetLock(paths.json, locked: true) }
        }
        guard xhsWriteFile(outputJSON, to: paths.json),
              xhsWriteFile(outputKV, to: paths.mmkv),
              xhsWriteFile(outputCRC, to: paths.crc) else {
            rollback()
            throw XHSError.failed(L("写入小红书配置失败（小红书可能正在运行或权限不足）"))
        }

        // 回读校验：任何一项不一致都恢复写入前的三份文件，避免留下半写入状态。
        var readbackOK = false
        if let readJSON = xhsReadFile(paths.json),
           let readObject = try? JSONSerialization.jsonObject(with: readJSON) as? [String: Any],
           let readKV = xhsReadFile(paths.mmkv),
           let readCRC = xhsReadFile(paths.crc),
           let readMap = try? XHSConfigCodec.decodeMMKV(readKV, crc: readCRC) {
            readbackOK = readJSON == outputJSON && readKV == outputKV && readCRC == outputCRC
            if readbackOK {
                for (key, profileValue) in xhsProfile {
                    let expected = enabled ? profileValue : false
                    let jsonValue = (readObject[key] as? NSNumber)?.boolValue
                    if jsonValue != expected || readMap[key] != Data([expected ? 1 : 0]) {
                        readbackOK = false
                        break
                    }
                }
            }
            if readbackOK {
                let jsonModels = readObject[xhsModelKey] as? [String]
                let kvModels = readMap[xhsModelKey].flatMap {
                    try? XHSConfigCodec.modelArray(fromArchive: $0)
                }
                let jsonCache = (readObject[xhsCacheKey] as? NSNumber)?.boolValue
                let kvCache = readMap[xhsCacheKey] == Data([enabled ? 1 : 0])
                readbackOK = jsonModels == models && kvModels == models &&
                    jsonCache == enabled && kvCache
            }
        }
        guard readbackOK else {
            rollback()
            throw XHSError.failed(L("小红书配置回读校验失败，已恢复写入前的配置"))
        }
        // 不锁定 JSON：UF_IMMUTABLE 会让小红书配置中心无法写回新 hash，
        // 导致每次启动重新拉取远端配置并覆盖 MMKV 中刚写入的开关。
    }
}
