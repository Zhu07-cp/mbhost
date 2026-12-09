//
//  MBLoader.h — 把改造过的 App 主二进制当 dylib 加载，并手工调用它的 LC_MAIN 入口
//
//  这里不加 NS_ASSUME_NONNULL：MBGuestBundle() 在 dlopen 之前就是 nil，
//  MBGuestImageBase() 在 dlopen 之前就是 NULL。加了 NS_ASSUME 就等于声明"永不返回空"，
//  实现里 return nil 会触发 -Wnullable-to-nonnull-conversion（CI 开 -Werror 就过不去）。
//
#import <Foundation/Foundation.h>
#include <stdint.h>

/// guest 目录 = 含 guest .app 的那一层（沙盒内）
/// 返回 0 成功；-1 dlopen / 目录失败；-2 找不到 LC_MAIN；-3 entry 返回非 0
int MBLoadGuest(NSString *guestAppPath, int argc, char *argv[]);

/// dlopen 之后的 guest 主二进制基址（= __TEXT 的运行时起点，含 slide）
uint8_t *MBGuestImageBase(void);

/// 伪造给 guest 看的 NSBundle mainBundle；未加载时为 nil
NSBundle *MBGuestBundle(void);
