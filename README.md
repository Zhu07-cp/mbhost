简体中文 | [English](#english)

# 液态玻璃助手 1.0.3（LiquidGlassHelper）

GitHub 仓库：**https://github.com/zhosix/LiquidGlassHelper**

在非 iPhone Duo 的直板机上，用数据层方式打开微信、QQ、X、微博、淘宝、小红书、哔哩哔哩、大众点评、TikTok 的液态玻璃界面。不注入、不重签、不越狱，只改应用本地的实验/灰度配置。

界面语言：简体中文 / English / Tiếng Việt / العربية / Русский

> 依赖 iOS 沙盒逃逸漏洞，会改写应用私有数据。风险自负，仅用于技术研究。

## 安装

| 文件 | 适用方式 | 说明 |
|---|---|---|
| `LiquidGlassHelper-1.0.3.ipa` | SideKite / AltStore / SideStore / Impactor / Sideloadly / LiveContainer | ad-hoc 签名，由侧载工具用自己的证书重签并写入匹配的 `application-identifier` |

> 直接安装到自己的设备：见「构建与打包」，用你自己的 Apple ID 自动签名即可（需已注册设备），仓库不提供开发者证书签名的 IPA。

**前提**

- iOS 26.0 – 27.3 (RC)
- 支持列表：微信 8.0.81、QQ 9.5.0、X、微博、淘宝、小红书、哔哩哔哩（国内版 / 国际版）、大众点评、TikTok 48.2.0（建议均为最新版本并已登录过）
- 官方小红书 9.58+ 的液态玻璃入口要求 iOS 27.1+；低于 27.1 可给自己的测试副本注入插件 `XHSLiquid.dylib`（见下）
- 未越狱 iPhone 直板机；普通安装需开启开发者模式（如提示）

## 使用

1. 彻底退出要修改的应用（上滑清掉后台）。
2. 打开「微信」「QQ」或「更多应用」里的对应开关，首次会自动检测并定位对应应用数据。
3. 重新打开对应应用查看效果。

开关语义：开 = 写入对应灰度/实验配置；关 = 还原到第一次修改前。

> 首次启动若提示「选择访问文件夹」，点按钮并在「文件」里选「我的 iPhone」或 iCloud 云盘中的任意文件夹（建议新建空文件夹，例如「液态玻璃」）。该文件夹仅作为系统访问凭证，不会被读取或修改。

## 小红书版本检查绕过（独立插件）

官方小红书 9.58+ 的首页/底栏液态玻璃入口要求 iOS 27.1。可给自己的无加密测试副本注入插件 [`XHSLiquid.dylib`](https://github.com/zhosix/XHSLiquid)，绕过与底栏相关的 8 个版本检查点；助手会按插件标记自动识别并放开开关。助手只做数据层配置，不修改任何安装包。

## 构建与打包

```bash
brew install xcodegen && xcodegen generate

# 1) 无签名构建（供打包 IPA）
xcodebuild -project LiquidGlassHelper.xcodeproj -scheme LiquidGlassHelper \
  -sdk iphoneos -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  -derivedDataPath build

# 2) 打包 IPA
UNSIGNED_APP=build/Build/Products/Release-iphoneos/LiquidGlassHelper.app \
  tools/package.sh

# 3) 可选：用本机 Xcode 账号自动签名（直接安装用，需注册设备）
xcodebuild -project LiquidGlassHelper.xcodeproj -scheme LiquidGlassHelper \
  -sdk iphoneos -configuration Release \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=<TEAM_ID> CODE_SIGN_STYLE=Automatic \
  -derivedDataPath build-signed
```

- push `main` → 只产 Actions Artifact。
- push `v*` tag → 自动创建 Release。

## 交流

- **QQ 群：1045595997**（[加群链接](https://qun.qq.com/universal-share/share?ac=1&authKey=68WjRxihKNF6h0Tiy3YRf38laumuG2iWqSZrljs%2FDKwlbXh3VdjMIr8sh6Q265Cx&busi_data=eyJncm91cENvZGUiOiIxMDQ1NTk1OTk3IiwidG9rZW4iOiIzR09ZT2t5OUNha2NUN1J3OUNTalBxaUJ2ZU13NW9QakNidDJRRWdRZnp5VmxidzBuWGNxRUpIUFN6QUR2MVVtIiwidWluIjoiOTE3NjM5OTUwIn0%3D&data=OaVYdY30H8XnRS8e4AAQ-WCIXe6GHpc23EtL1risW5EbjS003_o-Qvx90Ldgqm9eRgi1DVQ247bltYfuoLXR1A&svctype=4&tempid=h5_group_info)）
- **Telegram：[@sidekitezhosix](https://t.me/sidekitezhosix)**
- **GitHub：[zhosix/LiquidGlassHelper](https://github.com/zhosix/LiquidGlassHelper)**

## 许可

GPL-3.0。基于 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g)、[iOSVNNews/M7C10](https://github.com/iOSVNNews/M7C10)、[PIE-xu/WCDuoGlass](https://github.com/PIE-xu/WCDuoGlass)；哔哩哔哩 / 大众点评配置逻辑参考 [VincentGan260/GlassForSlabs](https://github.com/VincentGan260/GlassForSlabs)。内置 [zstd](https://github.com/facebook/zstd) 单文件解码器（BSD-3-Clause）。

仅用于技术研究与个人测试，请遵守当地法律与软件许可，风险自负。


---

## English

**Liquid Glass Helper 1.0.3** — GitHub: **https://github.com/zhosix/LiquidGlassHelper**

Enable the Liquid Glass UI on non-Duo (straight) iPhones for WeChat, QQ, X, Weibo, Taobao, Xiaohongshu, Bilibili, Dianping and TikTok, using only the apps' local experiment/rollout configuration — no injection, no re-signing, no jailbreak.

UI languages: 简体中文 / English / Tiếng Việt / العربية / Русский

> Relies on an iOS sandbox escape and modifies app private data. Use at your own risk; for technical research only.

### Installation

| File | Works with | Notes |
|---|---|---|
| `LiquidGlassHelper-1.0.3.ipa` | SideKite / AltStore / SideStore / Impactor / Sideloadly / LiveContainer | ad-hoc signed; the sideloading tool re-signs it with your certificate and a matching `application-identifier` |

> To install directly on your own device, see “Build & Package” below and let your own Apple ID sign it automatically (a registered device is required). The repository does not provide developer-signed IPAs.

**Requirements**

- iOS 26.0 – 27.3 (RC)
- Supported apps: WeChat 8.0.81, QQ 9.5.0, X, Weibo, Taobao, Xiaohongshu, Bilibili (CN / International), Dianping, TikTok 48.2.0 (use the latest versions and log in at least once)
- Official Xiaohongshu 9.58+ requires iOS 27.1+ for the Liquid Glass home/tab bar entry; below that, inject `XHSLiquid.dylib` into your own test copy (see below)
- Non-jailbroken straight iPhone; enable Developer Mode if prompted

### Usage

1. Completely quit the app you want to change (swipe it away in the app switcher).
2. Turn on the switch for WeChat, QQ, or the app under “More apps”. Data is detected and located automatically on first use.
3. Reopen the app to see the effect.

Switch behavior: On = write the rollout/experiment values; Off = restore the state from before the first change.

> If “Choose Access Folder” is shown on first launch, tap the button and pick any folder in On My iPhone or iCloud Drive (an empty folder such as “Liquid Glass” is recommended). It is only used as a system access credential and is never read or modified.

### Xiaohongshu version-check bypass (separate plugin)

Official Xiaohongshu 9.58+ requires iOS 27.1 for its Liquid Glass home/tab bar entry. You can inject the plugin [`XHSLiquid.dylib`](https://github.com/zhosix/XHSLiquid) into your own decrypted test copy to bypass the 8 version checks related to the tab bar; the helper detects the plugin marker and allows the switch. The helper itself only edits local configuration and never modifies any app package.

### Build & Package

```bash
brew install xcodegen && xcodegen generate

# 1) Unsigned build (for packaging the IPA)
xcodebuild -project LiquidGlassHelper.xcodeproj -scheme LiquidGlassHelper \
  -sdk iphoneos -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  -derivedDataPath build

# 2) Package IPA
UNSIGNED_APP=build/Build/Products/Release-iphoneos/LiquidGlassHelper.app \
  tools/package.sh

# 3) Optional: sign with your Xcode account for direct installation (registered device required)
xcodebuild -project LiquidGlassHelper.xcodeproj -scheme LiquidGlassHelper \
  -sdk iphoneos -configuration Release \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=<TEAM_ID> CODE_SIGN_STYLE=Automatic \
  -derivedDataPath build-signed
```

- Push to `main` → Actions artifact only.
- Push a `v*` tag → automatically creates a Release.

### Community

- **QQ group: 1045595997** ([join link](https://qun.qq.com/universal-share/share?ac=1&authKey=68WjRxihKNF6h0Tiy3YRf38laumuG2iWqSZrljs%2FDKwlbXh3VdjMIr8sh6Q265Cx&busi_data=eyJncm91cENvZGUiOiIxMDQ1NTk1OTk3IiwidG9rZW4iOiIzR09ZT2t5OUNha2NUN1J3OUNTalBxaUJ2ZU13NW9QakNidDJRRWdRZnp5VmxidzBuWGNxRUpIUFN6QUR2MVVtIiwidWluIjoiOTE3NjM5OTUwIn0%3D&data=OaVYdY30H8XnRS8e4AAQ-WCIXe6GHpc23EtL1risW5EbjS003_o-Qvx90Ldgqm9eRgi1DVQ247bltYfuoLXR1A&svctype=4&tempid=h5_group_info))
- **Telegram: [@sidekitezhosix](https://t.me/sidekitezhosix)**
- **GitHub: [zhosix/LiquidGlassHelper](https://github.com/zhosix/LiquidGlassHelper)**

### License

GPL-3.0. Based on [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g), [iOSVNNews/M7C10](https://github.com/iOSVNNews/M7C10) and [PIE-xu/WCDuoGlass](https://github.com/PIE-xu/WCDuoGlass); Bilibili / Dianping config logic refers to [VincentGan260/GlassForSlabs](https://github.com/VincentGan260/GlassForSlabs). Bundles the [zstd](https://github.com/facebook/zstd) single-file decoder (BSD-3-Clause).

For technical research and personal testing only. Follow local laws and software licenses; use at your own risk.
