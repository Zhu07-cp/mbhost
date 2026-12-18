//
//  AppContainer.h
//  枚举并定位其他 App 的 Data 容器（依赖 hotd0g 沙盒扩展）。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 枚举所有可访问的 App Data 容器（已申请 hotd0g 访问权）。
NSArray<NSString *> *WCAllAppDataContainers(NSMutableString *_Nullable log);

/// 按优先级查找包含指定标记文件的容器。
/// markerGroups：每个元素是一组相对容器根目录的路径，组内路径必须全部存在。
/// cacheKey：非空时把命中路径缓存在本 App 的 NSUserDefaults 中。
NSString *_Nullable WCAppContainerFind(NSString *cacheKey,
                                       NSArray<NSArray<NSString *> *> *markerGroups,
                                       NSMutableString *_Nullable log);

NS_ASSUME_NONNULL_END
