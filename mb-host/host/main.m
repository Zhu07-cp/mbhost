#import <UIKit/UIKit.h>
#import "MBAppDelegate.h"
#import "MBHostHook.h"

int main(int argc, char *argv[]) {
    @autoreleasepool {
        // 先装 interpose / swizzle，再进 UIApplicationMain。
        // 注意：dyld 在本进程 main() 之前就已经把 __DATA,__interpose 处理完了，
        // 这里做的是「取原始实现 + swizzle + 日志」，顺序上仍然必须在第一次
        // UIApplicationMain 之前。
        MBHostInstall();
        return UIApplicationMain(argc, argv, nil, @"MBAppDelegate");
    }
}
