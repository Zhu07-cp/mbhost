//
//  MBLoader.m
//
//  关键点：
//   1. guest 主二进制已被 mb_pack.py 改成 MH_DYLIB，所以能 dlopen
//   2. dylib 不走 LC_MAIN 启动，宿主必须自己取 entryoff 再手工调用
//   3. dlopen 返回的 handle 不是 image header，要用 _dyld_get_image_header 反查
//   4. dylib 的位置是 **宿主** 的 Frameworks/，不是 guest 目录（guest 目录里只有资源）：
//      微信的 LC_RPATH 是 @executable_path/Frameworks，@executable_path 指宿主可执行文件
//   5. 入口运行时地址 = image_header + (LC_MAIN.entryoff - __TEXT.fileoff)
//      __TEXT.fileoff 恒为 0（实测微信 8.0.74：__TEXT vmaddr=0x100000000 fileoff=0
//      vmsize=0x1b218000，LC_MAIN.entryoff=0x9bd1070 → 入口 0x109bd1070），
//      所以就是 header + entryoff；__PAGEZERO.vmsize 被压成 0 之后也不影响这条等式，
//      因为 vmaddr 在推导里两边抵消了，只剩文件偏移之间的差
//
#import "MBLoader.h"
#import "MBHostHook.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <dlfcn.h>
#import <os/log.h>
#include <string.h>
#include <stdarg.h>

// Darwin 上取 envp 的标准做法（<crt_externs.h> 只在部分 SDK 里可见，直接声明符号更稳）
extern char ***_NSGetEnviron(void);

static struct mach_header_64 *gGuestHeader = NULL;
static NSBundle *gGuestBundle = nil;

// 最近一次 MBLoadGuest 失败的原因（给 screen 上的报错用，只保存一份）。
// 为什么需要：真机上没接 Console 时，界面只有 rc=-1 一个数字，
// 而「AMFI 拒签」「地址空间不够」「找不到 LC_MAIN」都会走到 rc=-1/-2，长得一模一样。
static NSString *gMBLastLoadError = nil;

/// 压成单行并截断。两件事：
///  1) dlerror 里可能有换行（dyld 的 tried: 列表），上屏会把 label 撑得没法看；
///  2) **只保留头部是不够的** —— dyld 的错误串格式是
///     `dlopen(<很长的容器路径>, 0x5): tried: '<路径>' (code signature invalid (errno=1) ...)`，
///     真正有用的"原因"在中间/结尾，而容器路径本身就一百多字符，砍掉尾巴等于什么都没说。
///     所以取「头 40% + … + 尾 60%」。
static NSString *MBTruncateText(NSString *text, NSUInteger limit) {
    if (text == nil) {
        return nil;
    }
    NSString *flat = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (flat.length <= limit) {
        return flat;
    }
    NSUInteger headLen = limit * 2 / 5;
    NSUInteger tailLen = limit - headLen;
    NSString *head = [flat substringToIndex:headLen];
    NSString *tail = [flat substringFromIndex:(flat.length - tailLen)];
    return [NSString stringWithFormat:@"%@…%@", head, tail];
}

/// 记录一次失败原因。只在 MBLoadGuest 内部用。
static void MBSetLastLoadError(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    gMBLastLoadError = MBTruncateText(msg, 200);
}

NSString *MBLastLoadError(void) {
    return gMBLastLoadError;
}

// iOS 的 main 实际是 4 个参数：argc / argv / envp / apple。
// 第 4 个参数是 char **[]（apple 数组），不是 char **。
typedef int (*MBGuestMainFn)(int, char *[], char *[], char **[]);

static struct mach_header_64 *MBHeaderForPath(const char *needle) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name == NULL || needle == NULL) {
            continue;
        }
        if (strstr(name, needle) == NULL) {
            continue;
        }
        const struct mach_header *mh = _dyld_get_image_header(i);
        if (mh != NULL && mh->magic == MH_MAGIC_64) {
            return (struct mach_header_64 *)mh;
        }
    }
    return NULL;
}

/// 找到 LC_MAIN，算出入口相对 image header 的字节偏移。返回 NO 表示没有 LC_MAIN。
static BOOL MBFindEntryOffset(const struct mach_header_64 *mh, uint64_t *outOffset) {
    const uint8_t *base = (const uint8_t *)mh;
    const uint8_t *p = base + sizeof(struct mach_header_64);

    uint64_t entryoff = 0;
    uint64_t textFileoff = 0;
    BOOL haveMain = NO;
    BOOL haveText = NO;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmdsize < sizeof(struct load_command)) {
            return NO;              // header 坏了，别死循环
        }
        if (lc->cmd == LC_MAIN && lc->cmdsize >= sizeof(struct entry_point_command)) {
            entryoff = ((const struct entry_point_command *)lc)->entryoff;
            haveMain = YES;
        } else if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__TEXT", sizeof(seg->segname)) == 0) {
                textFileoff = seg->fileoff;
                haveText = YES;
            }
        }
        p += lc->cmdsize;
    }

    if (!haveMain) {
        return NO;
    }
    if (haveText && entryoff < textFileoff) {
        return NO;
    }
    // header 的运行时地址就是 __TEXT.vmaddr + slide，而 LC_MAIN.entryoff 是从
    // 文件头（= __TEXT.vmaddr 处）算起的文件偏移，所以：
    //     runtime = header + (vmaddr + entryoff - fileoff) - vmaddr = header + entryoff - fileoff
    *outOffset = haveText ? (entryoff - textFileoff) : entryoff;
    return YES;
}

NSBundle *MBGuestBundle(void) {
    return gGuestBundle;
}


uint8_t *MBGuestImageBase(void) {
    return (uint8_t *)gGuestHeader;
}

/// ①②③：按打包后的真实布局找改造过的 guest 主二进制（dylib）。找不到返回 nil。
///
/// 真实布局（微盒实测 / assemble_ipa.py）：
///   MBHost.app/Frameworks/WeChat.dylib       <- 主二进制在这里
///   MBHost.app/WeChatPayload/WeChat.app/     <- 只有资源，没有主二进制
/// 原因是 WeChat.dylib 的 LC_RPATH 是 @executable_path/Frameworks，
/// @executable_path 指的是**宿主**可执行文件，所以它只能待在宿主的 Frameworks/。
static NSString *MBFindGuestDylib(NSString *guestAppPath, NSString *name) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *fileName = [NSString stringWithFormat:@"%@.dylib", name];

    // ① 宿主 bundle 的 Frameworks/ —— 主路径。
    //    必须用 MBHostBundlePath，不能用 [NSBundle mainBundle]：后者已被接管成 guest。
    if (MBHostBundlePath.length > 0) {
        NSString *path = [[MBHostBundlePath stringByAppendingPathComponent:@"Frameworks"]
                          stringByAppendingPathComponent:fileName];
        if ([fm fileExistsAtPath:path]) {
            os_log(OS_LOG_DEFAULT, "[MB] dylib ① 命中宿主 Frameworks: %{public}@", path);
            return path;
        }
        os_log(OS_LOG_DEFAULT, "[MB] dylib ① 未命中: %{public}@", path);
    } else {
        os_log_error(OS_LOG_DEFAULT, "[MB] MBHostBundlePath 为空，宿主路径没在 install 时抓下来");
    }

    // ② guest 目录里的 Frameworks/（兼容把 dylib 塞进 guest 目录的旧布局）
    NSString *guestFrameworks = [[guestAppPath stringByAppendingPathComponent:@"Frameworks"]
                                 stringByAppendingPathComponent:fileName];
    if ([fm fileExistsAtPath:guestFrameworks]) {
        os_log(OS_LOG_DEFAULT, "[MB] dylib ② 命中 guest Frameworks: %{public}@", guestFrameworks);
        return guestFrameworks;
    }
    os_log(OS_LOG_DEFAULT, "[MB] dylib ② 未命中: %{public}@", guestFrameworks);

    // ③ guest 目录下的裸同名文件（没跑过 mb_pack 的包，主二进制还叫 WeChat）
    NSString *bare = [guestAppPath stringByAppendingPathComponent:name];
    if ([fm fileExistsAtPath:bare]) {
        os_log(OS_LOG_DEFAULT, "[MB] dylib ③ 命中 guest 裸文件: %{public}@", bare);
        return bare;
    }
    os_log(OS_LOG_DEFAULT, "[MB] dylib ③ 未命中: %{public}@", bare);

    return nil;
}

/// ④ 从已加载镜像里反查路径：名字含 needle 的那个 image
static NSString *MBLoadedImagePathFor(const char *needle) {
    if (needle == NULL) {
        return nil;
    }
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *imageName = _dyld_get_image_name(i);
        if (imageName == NULL) {
            continue;
        }
        if (strstr(imageName, needle) != NULL) {
            return [NSString stringWithUTF8String:imageName];
        }
    }
    return nil;
}

int MBLoadGuest(NSString *guestAppPath, int argc, char *argv[]) {
    NSFileManager *fm = [NSFileManager defaultManager];
    // 每次进来先清空：上一轮的原因不能残留到这一轮（成功时 MBLastLoadError() 必须是 nil）
    gMBLastLoadError = nil;

    if (guestAppPath == nil || ![fm fileExistsAtPath:guestAppPath]) {
        os_log_error(OS_LOG_DEFAULT, "[MB] guest app 不存在: %{public}@", guestAppPath);
        MBSetLastLoadError(@"guest 目录不存在: %@", guestAppPath ?: @"(nil)");
        return -1;
    }

    // guest bundle 必须在 dlopen 之前建好 —— guest 的 +load 里可能就摸 mainBundle
    gGuestBundle = [NSBundle bundleWithPath:guestAppPath];
    if (gGuestBundle == nil) {
        os_log_error(OS_LOG_DEFAULT, "[MB] bundle 打不开: %{public}@", guestAppPath);
        MBSetLastLoadError(@"bundle 打不开（Info.plist 缺失或坏了）: %@", guestAppPath);
        return -1;
    }

    NSString *name = guestAppPath.lastPathComponent.stringByDeletingPathExtension;
    NSString *dylibPath = MBFindGuestDylib(guestAppPath, name);      // ①②③
    if (dylibPath == nil) {
        // ④ 兜底：外部已经 dlopen 过这个 dylib 的话，从已加载镜像里反查路径
        NSString *needle = [name stringByAppendingString:@".dylib"];
        dylibPath = MBLoadedImagePathFor(needle.fileSystemRepresentation);
        if (dylibPath != nil) {
            os_log(OS_LOG_DEFAULT, "[MB] dylib ④ 命中已加载镜像: %{public}@", dylibPath);
        }
    }
    if (dylibPath == nil) {
        os_log_error(OS_LOG_DEFAULT, "[MB] 四级查找都没找到 %{public}@.dylib（宿主 bundle=%{public}@，guest=%{public}@）",
                     name, MBHostBundlePath, guestAppPath);
        MBSetLastLoadError(@"四级查找都没找到 %@.dylib（宿主 bundle=%@）", name, MBHostBundlePath ?: @"(空)");
        return -1;
    }

    os_log(OS_LOG_DEFAULT, "[MB] dlopen %{public}@", dylibPath);
    // RTLD_NOW：guest 的 __stubs 必须全部绑好再跑，避免入口落在未绑定的桩上
    void *handle = dlopen(dylibPath.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (handle == NULL) {
        const char *why = dlerror();
        os_log_error(OS_LOG_DEFAULT, "[MB] dlopen 失败: %{public}s", why ? why : "(dlerror 为空)");
        // 这一行就是真机上分「签名被拒 / 地址空间不够 / 依赖没签」的唯一依据，必须上屏
        MBSetLastLoadError(@"dlopen 失败: %s", why ? why : "(dlerror 为空)");
        return -1;
    }

    struct mach_header_64 *mh = MBHeaderForPath(dylibPath.lastPathComponent.fileSystemRepresentation);
    if (mh == NULL) {
        // 名字被 dyld 截断时退化为「最后加载的那个 image」
        uint32_t count = _dyld_image_count();
        if (count > 0) {
            const struct mach_header *last = _dyld_get_image_header(count - 1);
            if (last != NULL && last->magic == MH_MAGIC_64) {
                mh = (struct mach_header_64 *)last;
            }
        }
    }
    if (mh == NULL) {
        os_log_error(OS_LOG_DEFAULT, "[MB] 找不到 guest image header");
        MBSetLastLoadError(@"dlopen 成功但 dyld 镜像表里找不到 guest header（路径 %@）", dylibPath.lastPathComponent);
        return -1;
    }
    gGuestHeader = mh;

    uint64_t offset = 0;
    if (!MBFindEntryOffset(mh, &offset)) {
        os_log_error(OS_LOG_DEFAULT, "[MB] 找不到 LC_MAIN");
        MBSetLastLoadError(@"找不到 LC_MAIN（主二进制没改成 MH_DYLIB，或 header 被改坏）");
        return -2;
    }

    MBGuestMainFn entry = (MBGuestMainFn)((uint8_t *)mh + offset);
    os_log(OS_LOG_DEFAULT, "[MB] entry = %{public}p (header %{public}p + 0x%{public}llx)",
           (void *)entry, (void *)mh, offset);

    char **envp = *_NSGetEnviron();
    // 告诉 interpose 过来的 UIApplicationMain：「这次是 guest 在启动，拦下它」
    MBGuestEntryRunning = YES;
    int rc = entry(argc, argv, envp, NULL);
    MBGuestEntryRunning = NO;
    os_log(OS_LOG_DEFAULT, "[MB] guest main 返回 %d", rc);
    if (rc != 0) {
        MBSetLastLoadError(@"guest main 返回 %d（加载成功，是入口执行失败）", rc);
        return -3;
    }
    return 0;
}
