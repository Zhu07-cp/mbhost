//
//  MBLoader.m
//
//  关键点：
//   1. guest 主二进制已被 mb_pack.py 改成 MH_DYLIB，所以能 dlopen
//   2. dylib 不走 LC_MAIN 启动，宿主必须自己取 entryoff 再手工调用
//   3. dlopen 返回的 handle 不是 image header，要用 _dyld_get_image_header 反查
//   4. 入口运行时地址 = image_header + (LC_MAIN.entryoff - __TEXT.fileoff)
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

// Darwin 上取 envp 的标准做法（<crt_externs.h> 只在部分 SDK 里可见，直接声明符号更稳）
extern char ***_NSGetEnviron(void);

static struct mach_header_64 *gGuestHeader = NULL;
static NSBundle *gGuestBundle = nil;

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

int MBLoadGuest(NSString *guestAppPath, int argc, char *argv[]) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (guestAppPath == nil || ![fm fileExistsAtPath:guestAppPath]) {
        os_log_error(OS_LOG_DEFAULT, "[MB] guest app 不存在: %{public}@", guestAppPath);
        return -1;
    }

    // 必须在把 gGuestBundle 设上之前取宿主 bundle 路径：
    // 之后 +[NSBundle mainBundle] 已经被接管成 guest 了
    NSString *hostFrameworks = [[[NSBundle mainBundle] bundlePath]
                                stringByAppendingPathComponent:@"Frameworks"];

    // guest bundle 必须在 dlopen 之前建好 —— guest 的 +load 里可能就摸 mainBundle
    gGuestBundle = [NSBundle bundleWithPath:guestAppPath];
    if (gGuestBundle == nil) {
        os_log_error(OS_LOG_DEFAULT, "[MB] bundle 打不开: %{public}@", guestAppPath);
        return -1;
    }

    NSString *name = guestAppPath.lastPathComponent.stringByDeletingPathExtension;
    NSString *dylibPath = [guestAppPath stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"Frameworks/%@.dylib", name]];
    if (![fm fileExistsAtPath:dylibPath]) {
        // 兜底：pack.sh 的布局是宿主 Frameworks/，以及 app 根目录下的同名无扩展名文件
        dylibPath = [guestAppPath stringByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:dylibPath]) {
            dylibPath = [hostFrameworks stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"%@.dylib", name]];
        }
    }

    os_log(OS_LOG_DEFAULT, "[MB] dlopen %{public}@", dylibPath);
    // RTLD_NOW：guest 的 __stubs 必须全部绑好再跑，避免入口落在未绑定的桩上
    void *handle = dlopen(dylibPath.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (handle == NULL) {
        os_log_error(OS_LOG_DEFAULT, "[MB] dlopen 失败: %{public}s", dlerror());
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
        return -1;
    }
    gGuestHeader = mh;

    uint64_t offset = 0;
    if (!MBFindEntryOffset(mh, &offset)) {
        os_log_error(OS_LOG_DEFAULT, "[MB] 找不到 LC_MAIN");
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
    return rc == 0 ? 0 : -3;
}
