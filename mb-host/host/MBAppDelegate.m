//
//  MBAppDelegate.m — 装配顺序全在这里，顺序错一步就白屏
//
//   didFinishLaunching
//     ├─ 起一个占位 window（didFinishLaunching 返回时没有任何 window，iOS 会杀进程）
//     ├─ 定位 guest.app（首次从宿主 bundle 拷到沙盒可写位置）
//     ├─ MBHostSetGuestHome   隔离沙盒
//     ├─ MBLoadGuest          dlopen + 手工调 guest 的 LC_MAIN 入口
//     │    └─ guest 的 UIApplicationMain 被 interpose 拦下，delegate 类名落到 MBGuestDelegate
//     └─ 用那个类名接管 delegate，补调 didFinishLaunching（把宿主收到的 launchOptions 原样传下去）
//
#import <UIKit/UIKit.h>
#import <os/log.h>
#import <dispatch/dispatch.h>

#import "MBAppDelegate.h"
#import "MBLoader.h"
#import "MBHostHook.h"

// 报错界面必须由「静态强引用」持有：ARC 下局部 UIWindow 出了作用域就被释放，
// makeKeyAndVisible 之后窗口立刻消失 —— 黑底白字的提示根本看不见，只剩白屏。
static UIWindow *gMBFatalWindow = nil;

@interface MBAppDelegate ()
// window 已经在公共头里声明，这里只补一个内部属性
@property (nonatomic, strong) id guestDelegate;
@end

@implementation MBAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    os_log(OS_LOG_DEFAULT, "[MB] 宿主起得来");

    // 占位 window：UIKit 要求 didFinishLaunching 返回时至少有一个 window，
    // 否则 iOS 直接判定启动失败并杀掉进程。guest 的 delegate 稍后会建自己的
    // window 并 makeKeyAndVisible，把这个挤下去，所以不影响真实界面。
    [self installPlaceholderWindow];

    NSString *home = [self guestHomeFor:@"default"];
    NSString *guestApp = [self prepareGuestAppInHome:home];
    if (guestApp == nil) {
        [self showFatal:@"guest payload 没找到（宿主 bundle 里没有 WeChatPayload/*.app）"];
        return YES;
    }

    MBHostSetGuestHome(home);

    // argv[0] 用 guest 可执行文件的真实路径，和服务起真 App 时一致
    char *argv0 = (char *)guestApp.fileSystemRepresentation;
    int rc = MBLoadGuest(guestApp, 1, (char *[]){ argv0, NULL });
    os_log(OS_LOG_DEFAULT, "[MB] MBLoadGuest rc=%d delegate=%{public}@", rc, MBGuestDelegate);

    if (rc != 0) {
        [self showFatal:[NSString stringWithFormat:@"guest 起不来 rc=%d（看 Console 里 [MB] 开头的日志）", rc]];
        return YES;
    }
    if (MBGuestDelegate.length == 0) {
        [self showFatal:@"guest 没有调 UIApplicationMain（interpose 可能没生效）"];
        return YES;
    }

    [self attachGuestDelegateWithOptions:launchOptions];
    return YES;
}

#pragma mark - 占位 window

- (void)installPlaceholderWindow {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    UIViewController *splash = [[UIViewController alloc] init];
    splash.view.backgroundColor = [UIColor whiteColor];
    self.window.rootViewController = splash;
    [self.window makeKeyAndVisible];
}

#pragma mark - guest 定位

/// guest 沙盒根：Library/MBGuest/<ident>
/// 放 Library 不放 Documents：500MB 的 payload 落在 Documents 会被 iCloud 备份。
- (NSString *)guestHomeFor:(NSString *)ident {
    // 此时 MBGuestHome 还是 nil，NSSearchPath 走的是真·宿主路径
    NSString *library = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory,
                                                            NSUserDomainMask, YES).firstObject;
    if (library == nil) {
        library = NSTemporaryDirectory();
    }
    return [[library stringByAppendingPathComponent:@"MBGuest"] stringByAppendingPathComponent:ident];
}

/// 把宿主 bundle 里的 WeChatPayload/<name>.app 拷进 guest 沙盒，返回沙盒内路径。
- (NSString *)prepareGuestAppInHome:(NSString *)home {
    NSFileManager *fm = [NSFileManager defaultManager];

    // 必须用 MBHostBundlePath：+[NSBundle mainBundle] 已被接管成 guest 的 bundle，
    // 用它拼 WeChatPayload 会拼到 guest 沙盒里去
    NSString *hostBundle = MBHostBundlePath;
    if (hostBundle.length == 0) {
        os_log_error(OS_LOG_DEFAULT, "[MB] MBHostBundlePath 为空，退回 mainBundle（可能已被接管）");
        hostBundle = [[NSBundle mainBundle] bundlePath];
    }
    NSString *payload = [hostBundle stringByAppendingPathComponent:@"WeChatPayload"];
    NSString *guestName = nil;
    for (NSString *entry in [fm contentsOfDirectoryAtPath:payload error:NULL]) {
        BOOL isDir = NO;
        NSString *path = [payload stringByAppendingPathComponent:entry];
        if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir && [entry.pathExtension isEqualToString:@"app"]) {
            guestName = entry;
            break;
        }
    }
    if (guestName == nil) {
        os_log_error(OS_LOG_DEFAULT, "[MB] WeChatPayload 下没有 .app");
        return nil;
    }

    NSString *dst = [home stringByAppendingPathComponent:guestName];
    if ([fm fileExistsAtPath:[dst stringByAppendingPathComponent:@"Info.plist"]]) {
        return dst;
    }

    NSError *error = nil;
    if (![fm createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:&error]) {
        os_log_error(OS_LOG_DEFAULT, "[MB] 建沙盒失败: %{public}@", error);
        return nil;
    }
    // 整个 guest 沙盒排除 iCloud 备份
    [[NSURL fileURLWithPath:home] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];

    // bundle 是只读的，guest 要往里写缓存，必须搬到可写位置。
    // 注意：首次启动要拷几百 MB，可能顶到启动 watchdog（见 notes/host-review.md）
    NSString *src = [payload stringByAppendingPathComponent:guestName];
    error = nil;
    if (![fm copyItemAtPath:src toPath:dst error:&error]) {
        os_log_error(OS_LOG_DEFAULT, "[MB] 拷 payload 失败: %{public}@", error);
        return nil;
    }
    return dst;
}

#pragma mark - 接管 delegate

- (void)attachGuestDelegateWithOptions:(NSDictionary *)launchOptions {
    Class cls = NSClassFromString(MBGuestDelegate);
    if (cls == nil) {
        [self showFatal:[NSString stringWithFormat:@"找不到类 %@", MBGuestDelegate]];
        return;
    }
    self.guestDelegate = [[cls alloc] init];
    if (self.guestDelegate == nil) {
        [self showFatal:[NSString stringWithFormat:@"%@ 建不出来", MBGuestDelegate]];
        return;
    }

    // UIApplication.delegate 是 weak，必须自己持有（self.guestDelegate）
    UIApplication.sharedApplication.delegate = (id<UIApplicationDelegate>)self.guestDelegate;

    SEL sel = @selector(application:didFinishLaunchingWithOptions:);
    if ([self.guestDelegate respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [self.guestDelegate performSelector:sel
                                 withObject:UIApplication.sharedApplication
                                 withObject:launchOptions];
#pragma clang diagnostic pop
    } else {
        [self showFatal:[NSString stringWithFormat:@"%@ 没实现 didFinishLaunching", MBGuestDelegate]];
    }
}

#pragma mark - 报错也要看得见

- (void)showFatal:(NSString *)msg {
    os_log_error(OS_LOG_DEFAULT, "[MB] FATAL %{public}@", msg);

    void (^build)(void) = ^{
        UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        CGRect bounds = window.bounds;

        UIViewController *root = [[UIViewController alloc] init];
        root.view.backgroundColor = [UIColor blackColor];

        UILabel *label = [[UILabel alloc] initWithFrame:bounds];
        label.numberOfLines = 0;
        label.textAlignment = NSTextAlignmentCenter;
        label.text = msg;
        label.textColor = [UIColor whiteColor];
        label.backgroundColor = [UIColor blackColor];
        [root.view addSubview:label];

        window.rootViewController = root;
        [window makeKeyAndVisible];

        gMBFatalWindow = window;   // 强引用，活到进程结束
    };

    if ([NSThread isMainThread]) {
        build();
    } else {
        dispatch_async(dispatch_get_main_queue(), build);
    }
}

@end
