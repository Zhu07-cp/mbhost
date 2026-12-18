//
//  AppContainer.m
//

#import "AppContainer.h"
#import "WCHotd0g.h"

static NSString *const kAppContainerRoot = @"/private/var/mobile/Containers/Data/Application";

NSArray<NSString *> *WCAllAppDataContainers(NSMutableString *log) {
    NSArray<NSString *> *dirs = WCHDListDirectory(kAppContainerRoot, NULL);
    if (!dirs) {
        if (log) [log appendString:@"无法枚举 App Data 容器。\n"];
        return @[];
    }
    NSMutableArray<NSString *> *containers = [NSMutableArray arrayWithCapacity:dirs.count];
    for (NSString *dir in dirs) {
        if (WCHDEnsureAccess(dir, NULL)) [containers addObject:dir];
    }
    return containers;
}

static BOOL WCContainerHasMarkers(NSString *container, NSArray<NSString *> *markers) {
    if (!markers.count) return NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *rel in markers) {
        if (!rel.length) return NO;
        if (![fm fileExistsAtPath:[container stringByAppendingPathComponent:rel]]) return NO;
    }
    return YES;
}

static BOOL WCContainerMatchesAnyGroup(NSString *container, NSArray<NSArray<NSString *> *> *groups) {
    for (NSArray<NSString *> *group in groups) {
        if (WCContainerHasMarkers(container, group)) return YES;
    }
    return NO;
}

NSString *WCAppContainerFind(NSString *cacheKey,
                             NSArray<NSArray<NSString *> *> *markerGroups,
                             NSMutableString *log) {
    if (!markerGroups.count) return nil;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;

    if (cacheKey.length) {
        NSString *cached = [defaults stringForKey:cacheKey];
        if (cached.length) {
            if (WCHDEnsureAccess(cached, NULL) &&
                WCContainerMatchesAnyGroup(cached, markerGroups)) {
                return cached;
            }
            [defaults removeObjectForKey:cacheKey];
        }
    }

    NSArray<NSString *> *containers = WCAllAppDataContainers(log);
    for (NSArray<NSString *> *group in markerGroups) {
        for (NSString *container in containers) {
            if (!WCContainerHasMarkers(container, group)) continue;
            if (log) [log appendFormat:@"定位容器：%@（标记：%@）\n", container, group.firstObject];
            if (cacheKey.length) [defaults setObject:container forKey:cacheKey];
            return container;
        }
    }
    if (log) [log appendString:@"未找到匹配的应用数据容器。\n"];
    return nil;
}
