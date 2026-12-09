//
//  MBHostHook.h — 宿主对 guest 伪造的系统面
//
//  跨文件共享的只有这几样：安装入口、两个状态标志、guest 沙盒根、guest 的 delegate 类名。
//  故意不加 NS_ASSUME_NONNULL：这几个量天然可以为 nil（"还没设置"就是 nil），
//  加了反而要和实现里的 _Nullable 逐一配对，容易出 -Wnullability 的编译期摩擦。
//
#ifndef MB_HOST_HOOK_H
#define MB_HOST_HOOK_H

#import <Foundation/Foundation.h>

/// 宿主是否已经走过一次真·UIApplicationMain（只用于日志/顺序判断）
extern BOOL MBHostDidLaunch;

/// MBLoadGuest 手工调用 guest 入口函数期间为 YES。
/// 用它区分「宿主自己的 UIApplicationMain」和「guest 的 UIApplicationMain」，
/// 比数调用次数可靠：即使 dyld 没有把宿主自己那条绑定也 interpose 过来，判断依然正确。
extern BOOL MBGuestEntryRunning;

/// guest 的 UIApplicationMain 传进来的 delegate 类名（guest 起不来时为 nil）
extern NSString *MBGuestDelegate;

/// guest 的沙盒根（= NSHomeDirectory 对 guest 的返回值），nil 表示不隔离
extern NSString *MBGuestHome;

/// **宿主** app bundle 的路径。必须在 +[NSBundle mainBundle] 被接管**之前**抓下来：
/// 接管之后 mainBundle 返回的是 guest 的 bundle，任何"找宿主自己的 Frameworks/"
/// 代码都不能再依赖它。
extern NSString *MBHostBundlePath;

/// 在 main() 里、第一次 UIApplicationMain 之前调一次（内部 dispatch_once 防重入）
void MBHostInstall(void);

/// 切到 guest 上下文之前调；传 nil 表示不做路径隔离
void MBHostSetGuestHome(NSString *home);

#endif /* MB_HOST_HOOK_H */
