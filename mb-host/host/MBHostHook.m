//
//  MBHostHook.m
//
//  四个必须伪造的点，缺一个 guest 就白屏：
//   ① UIApplicationMain      —— guest 的 main 一进来就调它。宿主自己的那次放行，
//                               guest 的那次拦下（用 MBGuestEntryRunning 标志区分）：
//                               记下 delegate 类名，直接返回 0，把 runloop 让回给宿主。
//                               走 __DATA,__interpose。
//   ② CFBundleGetMainBundle  —— iOS 内部大量代码直接调这个 C 函数，只 swizzle
//                               -[NSBundle mainBundle] 是拦不住的。走 __DATA,__interpose。
//   ③ -[NSBundle mainBundle] —— 只影响 ObjC 层（NSBundle 自己会缓存，必须直接改实现）。
//   ④ NSHomeDirectory / NSSearchPathForDirectoriesInDomains
//                            —— 多开端隔离，每个 guest 一套 Documents/Library。走 __DATA,__interpose。
//
//  关于 __DATA,__interpose 的写法：replacee 字段必须是「被替换函数本身的地址」，
//  取一个函数指针变量的地址（&MBOrigXxx）是不行的 —— dyld 是按「地址相等」来建
//  替换表的，填变量地址永远不会命中任何一次符号绑定，interpose 静默失效，
//  后面再调 MBOrigXxx() 就是调空指针。这里统一用 Apple 官方 dyld-interposing.h 的形式：
//      { &替换函数, &真函数名 }
//
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <os/log.h>
#import <stdlib.h>
#import <string.h>

#import "MBHostHook.h"
#import "MBLoader.h"

BOOL MBHostDidLaunch        = NO;
BOOL MBGuestEntryRunning    = NO;
NSString *MBGuestDelegate   = nil;
NSString *MBGuestHome       = nil;
NSString *MBHostBundlePath  = nil;

// 系统 framework 的运行时路径（iOS 上是固定值，全部在 dyld shared cache 里）
#define MB_PATH_FOUNDATION "/System/Library/Frameworks/Foundation.framework/Foundation"
#define MB_PATH_UIKIT      "/System/Library/Frameworks/UIKit.framework/UIKit"
#define MB_PATH_UIKITCORE  "/System/Library/Frameworks/UIKitCore.framework/UIKitCore"
#define MB_PATH_CF         "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"

// Apple 官方的 interpose 写法（include/mach-o/dyld-interposing.h）
#define MB_INTERPOSE(replacement, replacee)                                     \
    __attribute__((used)) static struct {                                       \
        const void *replacement;                                                \
        const void *replacee;                                                   \
    } _interpose_##replacee __attribute__((section("__DATA,__interpose"))) = {  \
        (const void *)(unsigned long)&replacement,                              \
        (const void *)(unsigned long)&replacee,                                 \
    }

/// 从「已经加载的那个 framework」里取原始符号。
/// 必须用显式 handle：dlsym(RTLD_DEFAULT/RTLD_NEXT) 在 interpose 生效后可能把我们
/// 自己的替换函数还回来，那样一调就是无限递归。unwanted 就是做这层自检用的。
static void *MBOriginalSymbol(const char *framework, const char *symbol, const void *unwanted) {
    void *handle = dlopen(framework, RTLD_LAZY | RTLD_NOLOAD);
    if (handle == NULL) {
        handle = dlopen(framework, RTLD_LAZY);
    }
    if (handle == NULL) {
        os_log_error(OS_LOG_DEFAULT, "[MB] dlopen %{public}s 失败: %{public}s", framework, dlerror());
        return NULL;
    }
    void *addr = dlsym(handle, symbol);
    if (addr == NULL) {
        os_log_error(OS_LOG_DEFAULT, "[MB] dlsym %{public}s 失败", symbol);
        return NULL;
    }
    if (addr == unwanted) {
        os_log_error(OS_LOG_DEFAULT, "[MB] dlsym %{public}s 拿到了自己的替换函数，放弃", symbol);
        return NULL;
    }
    return addr;
}

#pragma mark - ① UIApplicationMain

// UIApplicationMain 由 <UIKit/UIApplication.h> 声明，这里不再重复声明
// （重复声明容易和 SDK 里的 _Nullable 标注打架）。

static int (*MBOrigUIApplicationMain)(int, char *[], NSString *, NSString *) = NULL;

static int MBUIApplicationMain(int argc, char *argv[], NSString *principal, NSString *delegate) {
    // 判据是「当前是不是在 MBLoadGuest 手工调 guest 入口的栈里」，不是「第几次被调用」。
    // 理由：宿主 main.m 里那次 UIApplicationMain 会不会被 dyld 一起 interpose 过来，
    // 取决于它对主可执行文件自身绑定的处理，不能当前提。用栈标志两种情况都对。
    if (!MBGuestEntryRunning) {
        MBHostDidLaunch = YES;
        os_log(OS_LOG_DEFAULT, "[MB] 宿主 UIApplicationMain delegate=%{public}@", delegate);
        if (MBOrigUIApplicationMain == NULL) {
            // 拿不到原函数就不能假装成功：返回非 0 让 main() 带走，至少日志里有痕迹
            os_log_error(OS_LOG_DEFAULT, "[MB] 拿不到真 UIApplicationMain，宿主无法启动");
            return 1;
        }
        return MBOrigUIApplicationMain(argc, argv, principal, delegate);
    }

    // 走到这里一定是 guest。
    // delegate 为空时退回 guest Info.plist 的 NSPrincipalClass，
    // 这和 UIKit 自己挑 delegate 的规则一致。
    NSString *name = delegate;
    if (name.length == 0) {
        id principalClass = [MBGuestBundle() objectForInfoDictionaryKey:@"NSPrincipalClass"];
        if ([principalClass isKindOfClass:[NSString class]]) {
            name = (NSString *)principalClass;
        }
    }
    MBGuestDelegate = [name copy];
    os_log(OS_LOG_DEFAULT, "[MB] 拦下 guest UIApplicationMain, delegate=%{public}@", MBGuestDelegate);
    return 0;
}

MB_INTERPOSE(MBUIApplicationMain, UIApplicationMain);

#pragma mark - ② CFBundleGetMainBundle

// CFBundleGetMainBundle 由 <CoreFoundation/CFBundle.h> 声明，不重复声明。

static CFBundleRef (*MBOrigCFGetMainBundle)(void) = NULL;

// 进程级缓存，故意不 CFRelease：guest 全程都在用，进程结束才需要释放
static CFBundleRef gMBGuestCFBundle = NULL;

static CFBundleRef MBCFBundleGetMainBundle(void) {
    NSBundle *guest = MBGuestBundle();
    if (guest != nil) {
        if (gMBGuestCFBundle == NULL) {
            gMBGuestCFBundle = CFBundleCreate(kCFAllocatorDefault, (__bridge CFURLRef)guest.bundleURL);
        }
        if (gMBGuestCFBundle != NULL) {
            return gMBGuestCFBundle;
        }
    }
    if (MBOrigCFGetMainBundle != NULL) {
        return MBOrigCFGetMainBundle();
    }
    // 取不到原函数时绝不能调 CFBundleGetMainBundle()（那就是我们自己，会无限递归）
    return NULL;
}

MB_INTERPOSE(MBCFBundleGetMainBundle, CFBundleGetMainBundle);

#pragma mark - ③ -[NSBundle mainBundle]

static NSBundle *(*MBOrigMainBundle)(id, SEL) = NULL;

static NSBundle *MBMainBundle(id self, SEL _cmd) {
    NSBundle *guest = MBGuestBundle();
    if (guest != nil) {
        return guest;
    }
    return MBOrigMainBundle ? MBOrigMainBundle(self, _cmd) : nil;
}

#pragma mark - ④ 路径隔离

static NSString *(*MBOrigNSHomeDirectory)(void) = NULL;

static NSString *MBHomeDirectory(void) {
    if (MBGuestHome != nil) {
        return MBGuestHome;
    }
    if (MBOrigNSHomeDirectory != NULL) {
        return MBOrigNSHomeDirectory();
    }
    // 兜底：沙盒里 HOME 环境变量就是容器根，和 NSHomeDirectory 的语义一致
    const char *home = getenv("HOME");
    return home ? [NSString stringWithUTF8String:home] : @"/";
}

MB_INTERPOSE(MBHomeDirectory, NSHomeDirectory);

static NSArray<NSString *> *(*MBOrigSearchPath)(NSSearchPathDirectory, NSSearchPathDomainMask, BOOL) = NULL;

static NSArray<NSString *> *MBSearchPath(NSSearchPathDirectory dir, NSSearchPathDomainMask mask, BOOL expand) {
    if (MBGuestHome == nil) {
        return MBOrigSearchPath ? MBOrigSearchPath(dir, mask, expand) : @[];
    }

    NSString *sub = nil;
    switch (dir) {
        case NSDocumentDirectory:           sub = @"Documents"; break;
        case NSLibraryDirectory:            sub = @"Library"; break;
        case NSCachesDirectory:             sub = @"Library/Caches"; break;
        case NSApplicationSupportDirectory: sub = @"Library/Application Support"; break;
        case NSApplicationDirectory:        sub = @"Applications"; break;
        default: break;
    }
    if (sub == nil) {
        // 不认识的目录类型交回系统。注意：系统实现内部用的是「真·NSHomeDirectory」，
        // 所以这种少见目录会拿到宿主路径（已知限制，见 notes/host-review.md）
        return MBOrigSearchPath ? MBOrigSearchPath(dir, mask, expand) : @[];
    }

    NSString *path = [MBGuestHome stringByAppendingPathComponent:sub];
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return @[ path ];
}

MB_INTERPOSE(MBSearchPath, NSSearchPathForDirectoriesInDomains);

#pragma mark - 安装

void MBHostInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // 第一件事：在接管 mainBundle **之前**把宿主 bundle 路径抓下来。
        // 打包后的布局是 MBHost.app/Frameworks/WeChat.dylib，dylib 必须去宿主
        // bundle 里找；而接管之后 +[NSBundle mainBundle] 返回的是 guest 的 bundle。
        MBHostBundlePath = [[[NSBundle mainBundle] bundlePath] copy];
        os_log(OS_LOG_DEFAULT, "[MB] host bundle = %{public}@", MBHostBundlePath);

        // ObjC 层：+[NSBundle mainBundle] 是「类方法」，必须 class_getClassMethod。
        // 用 class_getInstanceMethod 会拿到 NULL，method_setImplementation(NULL, ...) 直接崩。
        Method method = class_getClassMethod([NSBundle class], @selector(mainBundle));
        if (method != NULL) {
            MBOrigMainBundle = (NSBundle *(*)(id, SEL))method_getImplementation(method);
            method_setImplementation(method, (IMP)MBMainBundle);
        } else {
            os_log_error(OS_LOG_DEFAULT, "[MB] 找不到 +[NSBundle mainBundle]，mainBundle 未接管");
        }

        // C 层：先取原始实现，再让 __DATA,__interpose 段负责把新绑定指过来。
        // 显式转成各自的确切函数类型，避免 void* <-> 函数指针的 C 警告。
        MBOrigUIApplicationMain =
            (int (*)(int, char *[], NSString *, NSString *))MBOriginalSymbol(MB_PATH_UIKIT, "UIApplicationMain",
                                                                              (void *)&MBUIApplicationMain);
        if (MBOrigUIApplicationMain == NULL) {
            MBOrigUIApplicationMain =
                (int (*)(int, char *[], NSString *, NSString *))MBOriginalSymbol(MB_PATH_UIKITCORE, "UIApplicationMain",
                                                                                  (void *)&MBUIApplicationMain);
        }
        MBOrigCFGetMainBundle =
            (CFBundleRef (*)(void))MBOriginalSymbol(MB_PATH_CF, "CFBundleGetMainBundle",
                                                    (void *)&MBCFBundleGetMainBundle);
        MBOrigNSHomeDirectory =
            (NSString *(*)(void))MBOriginalSymbol(MB_PATH_FOUNDATION, "NSHomeDirectory",
                                                  (void *)&MBHomeDirectory);
        MBOrigSearchPath =
            (NSArray<NSString *> *(*)(NSSearchPathDirectory, NSSearchPathDomainMask, BOOL))
                MBOriginalSymbol(MB_PATH_FOUNDATION, "NSSearchPathForDirectoriesInDomains",
                                 (void *)&MBSearchPath);

        os_log(OS_LOG_DEFAULT, "[MB] hooks installed: UIApplicationMain=%{public}p home=%{public}p search=%{public}p cf=%{public}p",
               (void *)MBOrigUIApplicationMain, (void *)MBOrigNSHomeDirectory,
               (void *)MBOrigSearchPath, (void *)MBOrigCFGetMainBundle);

        // 自检：如果 dyld 承认了 interpose，RTLD_DEFAULT 查回来的应该是我们的替换函数。
        // 这不是硬性判据（不同 dyld 版本行为不同），只用来留日志。
        void *probe = dlsym(RTLD_DEFAULT, "UIApplicationMain");
        os_log(OS_LOG_DEFAULT, "[MB] interpose 自检: dlsym(UIApplicationMain)=%{public}p 替换函数=%{public}p",
               probe, (void *)&MBUIApplicationMain);
    });
}

void MBHostSetGuestHome(NSString *home) {
    MBGuestHome = [home copy];
    if (home == nil) {
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *sub in @[ @"", @"Documents", @"Library", @"Library/Caches", @"Library/Application Support", @"tmp" ]) {
        NSString *path = sub.length ? [home stringByAppendingPathComponent:sub] : home;
        [fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
    }
}
