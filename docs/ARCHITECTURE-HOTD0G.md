# 1.0.2 架构：hotd0g 后端

## 调用链

```
SwiftUI (ContentView)
  └─ AppModel.bootstrap()                       后台线程（自动检测）
       ├─ WCBackendProbe(report)                WCSandbox.m
       │    └─ WCHDProbe()                      WCHotd0g.m
       │         ├─ HDConnect()                 NSXPCConnection → com.apple.siri.VoiceShortcuts.xpc
       │         │    └─ HDProbeConnection()    用自己 tmp 目录的书签探 resolveBookmarkData
       │         └─ HDEnsureCarrier()           已保存的选择器书签 → 自动载体
       │              └─ WCHDSetCarrierURL()    文件夹选择器保存的 fp 书签（普通安装兜底）
       ├─ WCExptDirectories()                   WCSandbox.m
       │    ├─ WCWeChatDataContainer()
       │    ├─ WCGrantAccess(container)          → WCHDEnsureAccess()
       │    ├─ WCDirectMmexptDirectories()       Phase 0：Library/WechatPrivate/<账号>/mmexpt …
       │    └─ WCScanTree()                      兜底：容器全树扫描（opendir，预算 + 超时）
       ├─ WCExptAccountInfos()                  WCSandbox.m
       │    ├─ Documents/MMappedKV/mmsetting.archive.<wxid>  MMKV key 86=wxid / 87=微信号
       │    ├─ MD5(wxid) 匹配 Documents/<MD5> 账号目录
       │    └─ 旧版回退：mmsetting.archive / localinfo.lst（NSKeyedArchiver）
       ├─ WQQGlassStatus(preferredUIN)           QQGlass.m
       │    ├─ AppContainer 全容器扫描定位（按标记文件 + 缓存）
       │    ├─ Documents/<uin>/accountInfo.data NSKeyedArchiver → 多账号昵称
       │    ├─ Library/Preferences/com.tencent.mqq.plist  qq_liquid_glass_enabled_<uin>
       │    ├─ Documents/mmkv/<uin>_mmkv.UnitedConfig.storage  qq_liquid_glass_enabled_key_switch
       │    └─ 修改后重算 CRC32 并写 .crc 的 m_crcDigest / m_actualSize
       └─ ExtraAppsStore.probeAll()              ExtraApps.swift
            ├─ X：TFSFeatureSwitches NSKeyedArchiver overrideConfig + 偏好 gate
            ├─ 微博：WBAB2 plist AB 字典 + 已有 Alchemy 行
            ├─ 淘宝：Orange TBUIKitConfig JSON + 配对启动缓存
            └─ 小红书：configCenter .representation JSON（34 键，可加 UF_IMMUTABLE；要求 iOS 27.1+）
```

用户在选择器里选好文件夹时：`AppModel.selectCarrier()` → `WCHDSetCarrierURL()`（保存书签并安装载体）→ 重新 `bootstrap()`。

```
AppModel.setSwitch()
  └─ WCExptInsert.writeKey / restoreKey        ExptInsert.m（沿用 1.0.2）
       └─ WCExptStore.readFile / writeData     ExptStore.m
            ├─ WCGrantAccess(mmexpt 目录)      → WCHDEnsureAccess()
            └─ open/openat/read/write          hotd0g 扩展对目录整棵子树生效
```

## 关键文件

| 文件 | 职责 | 来源 |
|---|---|---|
| `WCHotd0g.h/.m` | XPC 连接、书签字节级改写（`0x2070`）、载体发现、Photos / LocalStorage / 普通书签三条路线、诊断 | 改编自 hotd0g `Hotd0gShim.m` 与 M7C10 `WQHotd0gBridge.m` |
| `WCSandbox.h/.m` | 门面：`WCGrantAccess` / `WCReleaseAccess`、微信容器定位、mmexpt 直接定位 + 全树扫描、多账号名称解析（MMKV + 旧版归档回退） | 1.0.2 的结构，替换授权与容器定位实现 |
| `QQGlass.h/.m` | QQ 容器定位、多账号识别与昵称解析、偏好 plist 读写、UnitedConfig MMKV 解析/追加/还原与 CRC32 元数据维护 | 新增（基于 QQ 9.5.0 实测格式） |
| `AppContainer.h/.m` | 枚举 App Data 容器并按标记文件查找/缓存容器路径 | 新增 |
| `ExtraApps.swift` | 淘宝 / X / 微博 / 小红书配置读写与原子校验 | 新增（格式参考 GPL-3 社区实现） |
| `ExptStore.*` | mmexpt 文件读写、备份、回读校验 | 1.0.2 未改 |
| `ExptInsert.*` | PBCoder 容器编解码、插入 / 幂等覆盖 / 还原 / hexdump / verify | 1.0.2 未改 |
| `PBWire.*` | protobuf 线格式展平解析与等长改写 | 1.0.2 未改 |

## QQ 液态玻璃配置

QQ 9.5.0 的底栏液态玻璃同时依赖两处本地状态：

1. `Library/Preferences/com.tencent.mqq.plist` → `qq_liquid_glass_enabled_<uin>`（布尔）；
2. `Documents/mmkv/<uin>_mmkv.UnitedConfig.storage`（MMKV）→ key `qq_liquid_glass_enabled_key_switch`，值为 1 字节布尔。

`QQGlass.m` 解析 MMKV 主文件（`actualSize` + 项大小 varint + key/value 序列）定位该 key：
- 已存在（长度 1 字节，当前 QQ 版本常见）：原地写 0/1；
- 不存在（新账号或旧版本状态）：在数据区末尾追加一条 key/value，并更新文件头 `actualSize` 与 `.crc` 元数据里的 `m_actualSize`；
- 每次写入后对数据区 `[4, 4 + actualSize)` 重算 CRC32，写入 `.crc` 的 `m_crcDigest`（偏移 0）与 `m_actualSize`（偏移 28）。

QQ 多账号：扫描 `Documents/<uin>/accountInfo.data`（NSKeyedArchiver）解析昵称，并与 `Documents/mmkv/<uin>_mmkv.UnitedConfig.storage` 配对；`msgListSnapshotUin` 对应账号排最前，其余按资料更新时间排序。界面菜单沿用微信账号切换模式，每个账号独立保存修改前记录（`liquidglasshelper.qq.record.<uin>`）与开关状态。

首次开启前的偏好与 MMKV 原值记录在 App `NSUserDefaults`（`liquidglasshelper.qq.record.<uin>`）；关闭时恢复原值，若该 key 原本不存在且追加项仍在数据区末尾，则截断回原始大小并重算 CRC，否则写入 false。

## 其他应用配置

- **X**：读取当前账号的 `TFSFeatureSwitches` 归档（保留未知对象与 UID 引用），在 `overrideConfig.values` 写入 `ios_liquid_glass_redesign_enabled`（开启时附加确证 `dummy_test1` 常量），并同步 `com.atebits.Tweetie2*.plist` 的 `T1LiquidGlassRedesignPersistedGate`。
- **微博**：向 `WBAB2GlobalConfiguration.plist` 与所有 `<uid>_WBAB2Configuration.plist` 的 `WBAB2ServerABDictionaryConfiguration` 写入三个玻璃实验键（字符串 `"true"/"false"`），同步已有的 `com.mobileconfig.alchemy.session-user-<uid>` 实验行（布尔值）。
- **淘宝**：改写 `Documents/orange_storage/orange_config_<a>_<b>_TBUIKitConfig.json` 与配对的 `orange_launch_configs_<a>_<b>.json` 中 `name=TBUIKitConfig` 的 `content` 字符串字段（`DeprecatedSystemTabV2` / `enableIPadCustomTabBar` 等）。
- **小红书**：对 `storage.infra.configCenter.representation` 做文本级 JSON 键替换/追加 34 个 `ios_*liquid_glass*` 开关并校验 JSON；开启后加 `UF_IMMUTABLE`，关闭时解锁并全部写 false。

## 授权 API 的形状

1.0.2 的 `WCGrantAccess(path, &method)` 返回 `int64_t` 令牌句柄，用完 `WCReleaseAccess(handle)`。
hotd0g 的扩展由进程持有，没有句柄也不能单独释放，所以 2.0 保持**同样的签名**：

- 成功返回 `0`，失败返回 `-1`；
- `WCReleaseAccess` 变成空实现；
- `method` 输出路线（`Photos 穿越` / `LocalStorage fid` / `普通书签` / `已有权限` …）。

这样 `ExptStore` / `ExptInsert` 一行都不用改。

## 三条路线的判定

每条路线都必须通过 `WCHDIsAccessible()`（真的 `opendir` / `open` 一次）才算成功 ——
「解析返回了 wrapper」不等于「本进程能打开」。失败原因会写进状态与日志：

```
授权 xxxx 失败（photos=解析到 /… 但仍被拒（Operation not permitted），fid=…，plain=…）
```

## 载体

`HDEnsureCarrier()` 只接受**真实的** `fp:` 标识符（`0x2070` 记录以 `fp:/` 开头），
从中取出 blob，然后把整条记录换成伪造的 provider/domain/item 再用 `HDRebuildWithKey` 重建书签。

候选顺序：

1. 文件夹选择器保存的 `0x2070` 书签（普通安装 / iOS 18、27 的可靠兜底，选一次后记住）；
2. 本 App 的 `Documents/载体.txt`；
3. `/private/var/mobile/Library/Mobile Documents`、`com~apple~CloudDocs`；
4. 本 App 的 iCloud 容器、App Group 的 `File Provider Storage`。

自动载体都找不到时，界面会出现「选择访问文件夹」卡片，引导用户选择「我的 iPhone」或 iCloud 云盘中的任意文件夹。

## 与 1.0.2 的兼容点

- `WCExptDirectories` 的返回语义、日志格式、Phase 0 + 全树扫描、预算/超时逻辑不变；
- 停止条件与「假阴性」修复不变（预算耗尽/超时不会断言 mmexpt 不存在）；
- `WCBackendProbe` 取代了原来的 App Group / 对照组诊断；
- 普通安装不再限定 LiveContainer；状态与失败分类用于引导选择文件夹或提示签名问题。

## 尚未验证的部分

- 本工程在 Linux 上只做了静态检查（括号/预处理平衡、符号定义、plist 结构、残留引用）；
- 没有在真机上验证 hotd0g 三条路线与微信 8.0.81 的完整闭环；
- 真机首跑建议顺序：检测后端能力 → 定位实验目录 → 扫描 → 开关 → 冷启动微信。