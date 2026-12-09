# mb-host —— 微盒那一套的可控复刻版

不是 fork，是从字节层重新实现的。核心结论：**微盒对微信主二进制的改造，一共动 10 个字节，没有别的。**

```
off 0x0C   filetype        2 (MH_EXECUTE) -> 6 (MH_DYLIB)
off 0x31   __PAGEZERO.segname[9]   'O' -> '0'     把段改名，dyld 不再按 __PAGEZERO 特殊处理
off 0x40   __PAGEZERO.vmsize       0x100000000 -> 0   4GB 归零，不占地址空间
off 0x40F0 LC_CODE_SIGNATURE.dataoff  -> 0
off 0x40F4 LC_CODE_SIGNATURE.datasize -> 0        旧签名作废，交给后面重签
```

**验证方式**：拿 `WeChat 8.0.74` 原版主二进制跑 `tools/mb_pack.py`，产出与微盒包里的 `Frameworks/WeChat.dylib` **SHA-256 完全一致** —

```
36a37ef0d79632c28f6c2aaf63838dba64b8693c37ae25040ac42ab12c9a61c2
```

两边都是 526,933,120 字节。这是「复刻」能做到的最强证据。

---

## 目录

```
mb-host/
├── host/                     宿主 App 源码（要 Mac 编译）
│   ├── main.m                MBHostInstall() 后进 UIApplicationMain
│   ├── MBAppDelegate.h/.m    装配顺序：找 payload -> 隔离沙盒 -> dlopen -> 接管 delegate
│   ├── MBLoader.h/.m         Mach-O 解析 + dlopen + 取 LC_MAIN 调入口
│   ├── MBHostHook.m          ① UIApplicationMain interpose ② mainBundle swizzle ③ 路径隔离
│   ├── Info.plist            UIBackgroundModes 必须和 guest 对齐，否则同进程申请不到
│   └── MBHost.entitlements
├── project.yml               xcodegen 工程描述
├── build.sh                  编译
└── pack.sh                   组包 + 重签
```

```
tools/mb_pack.py              改 header（已实测，与微盒逐字节相同）
```

---

## 三条路线，按代价从低到高

### A. 只改一个包（Windows 就能跑，不编译）

手上有任何一份 `.ipa`，只想把它的主二进制改成 dylib：

```bash
python tools/mb_pack.py Payload/WeChat.app/WeChat -o /tmp/WeChat.dylib
```

会打出 5 处改动和 `entryoff`，并写一个 `.json` sidecar 给宿主读。

### B. 用现成壳重签（不需要 Mac 编译）

```bash
# 1. 拿一个已签名的空壳 app（或者微盒那个 unsigned 包里的 WeChatBox.app）
# 2. 用 pack.sh 的搬运逻辑组装，再用 zsign 重签
zsign -k cert.p12 -p 123456 -m a.mobileprovision -b com.you.host -o out.ipa Payload/
```

`zsign` 有 Windows release：https://github.com/zhlynn/zsign/releases

这条路的限制：**壳和 payload 必须同版本**。微盒的壳里带着按版本生成的接口表，换微信版本会崩。

### C. 自己编译宿主（完整可控，要 Mac）

```bash
brew install xcodegen
cd mb-host
TEAM_ID=你的团队ID ./build.sh Release
./pack.sh WeChat.ipa out.ipa --p12 c.p12 --pass 123456 --prov a.mobileprovision
```

---

## 宿主这边三个必须伪造的点

缺一个就白屏，源码里各自标了位置：

| # | 伪造对象 | 为什么 | 实现 |
|---|---|---|---|
| ① | `UIApplicationMain` | guest 的 `main` 一进来就调它。不拦，UIKit 会以为要起第二个 App 直接崩 | `__DATA,__interpose` 段，用 `MBHostDidLaunch` 标志区分第一次（宿主）和第二次（guest） |
| ② | `-[NSBundle mainBundle]` | guest 全程靠它读自己的 Info.plist、定位资源 | swizzle，`MBGuestBundle()` 有值就返回它 |
| ③ | `NSHomeDirectory` / `NSSearchPathForDirectoriesInDomains` | 多开隔离，每个 guest 一套 Documents/Library | swizzle，落到 `Library/MBGuest/<id>/` |

还有一个容易漏的：**guest 的 framework 必须放在宿主的 `Frameworks/` 下**，不是 guest 自己的目录。因为微信的 `LC_RPATH` 是 `@executable_path/Frameworks`，而 `@executable_path` 指向的是宿主可执行文件。`pack.sh` 里的搬运逻辑就是干这个。

---

## 已验证 / 未验证

| 项 | 状态 |
|---|---|
| `mb_pack.py` 对微信 8.0.74 的改造 | ✅ 已实测，与微盒 dylib SHA-256 相同 |
| `pack.sh` 组装流程（改 header、搬 framework、打 zip） | ✅ 已跑通（用最小 guest 样本测） |
| 宿主 `MBHost.app` 编译 | ❌ 未执行 —— 本机没有 Xcode/arm64 工具链 |
| 真机启动 guest、UI 起来 | ❌ 未执行 |

宿主代码按 iOS 15 / arm64 写，语法与 API 都对得上，但没跑过编译器。第一次编译大概率要修 1–2 个 warning 级别的问题（`__interpose` 段的符号可见性、`MBGuestHome` 的跨文件声明）。这是唯一需要你在 Mac 上补的一步。

---

## 已知的坑，按出现顺序

1. **`dlopen` 500MB 的 dylib 要几秒**，且 `LC_DYLD_CHAINED_FIXUPS` 的 bind 数量巨大。第一次加个启动页，别让用户以为死了。
2. **微信 8.0.74 的 `MinimumOSVersion` 是 15.0**，宿主不能低于这个。
3. **`Info.plist` 的 `UIBackgroundModes` 必须覆盖 guest 要的**（微信要 location / audio / fetch / voip / remote-notification / network-authentication）。同一进程共用一份 entitlements，宿主没声明的，guest 申请不到。
4. **`UIApplicationSceneManifest`**：微信只在 CarPlay 那条路用 scene，主界面还是传统 window。所以 `UIApplicationMain` + delegate 那条老路径成立。如果你的目标 App 用 `SceneDelegate`，`MBHostHook.m` 里还要拦 `UISceneConfiguration`，思路一样。
5. **改完必须重签**，`LC_CODE_SIGNATURE` 已经被清零，不签装不上。
