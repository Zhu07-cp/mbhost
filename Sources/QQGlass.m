//
//  QQGlass.m
//

#import "QQGlass.h"
#import "AppContainer.h"
#import "WCHotd0g.h"

#include <dlfcn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

static NSString *const kQQPrefsRelative = @"Library/Preferences/com.tencent.mqq.plist";
static NSString *const kQQPrefPrefix = @"qq_liquid_glass_enabled_";
static NSString *const kQQGrayKey = @"qq_liquid_glass_enabled_key_switch";
static NSString *const kQQMMKVDirRelative = @"Documents/mmkv";
static NSString *const kQQContainerCacheKey = @"liquidglasshelper.qq.container";
static NSString *const kQQRecordPrefix = @"liquidglasshelper.qq.record.";

#pragma mark - 基础编码

static BOOL QQReadVarint(const uint8_t *bytes, NSUInteger length, NSUInteger *offset, uint64_t *out) {
    uint64_t value = 0;
    int shift = 0;
    NSUInteger i = *offset;
    while (i < length && shift < 64) {
        uint8_t byte = bytes[i++];
        value |= (uint64_t)(byte & 0x7F) << shift;
        if (!(byte & 0x80)) {
            *offset = i;
            *out = value;
            return YES;
        }
        shift += 7;
    }
    return NO;
}

static NSUInteger QQWriteVarint(uint8_t *dst, uint64_t value) {
    NSUInteger n = 0;
    do {
        uint8_t byte = (uint8_t)(value & 0x7F);
        value >>= 7;
        if (value) byte |= 0x80;
        dst[n++] = byte;
    } while (value);
    return n;
}

static uint32_t QQCRC32(const uint8_t *data, NSUInteger length) {
    static uint32_t table[256];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
            table[i] = c;
        }
    });
    uint32_t crc = 0xFFFFFFFFu;
    for (NSUInteger i = 0; i < length; i++) crc = table[(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
    return crc ^ 0xFFFFFFFFu;
}

static BOOL QQPwriteAll(int fd, const void *bytes, size_t length, off_t offset) {
    const uint8_t *p = bytes;
    size_t done = 0;
    while (done < length) {
        ssize_t n = pwrite(fd, p + done, length - done, offset + (off_t)done);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            return NO;
        }
        done += (size_t)n;
    }
    return YES;
}

static NSString *QQDigitsString(id value) {
    NSString *string = nil;
    if ([value isKindOfClass:NSString.class]) string = value;
    else if ([value isKindOfClass:NSNumber.class]) string = [(NSNumber *)value stringValue];
    if (!string.length) return nil;
    NSCharacterSet *nonDigits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    if ([string rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return nil;
    if (string.length < 4 || string.length > 16) return nil;
    return string;
}

#pragma mark - 容器与账号

static NSString *QQPrefsPath(NSString *container) {
    return [container stringByAppendingPathComponent:kQQPrefsRelative];
}

static NSString *QQStoragePath(NSString *container, NSString *uin) {
    return [container stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@/%@_mmkv.UnitedConfig.storage", kQQMMKVDirRelative, uin]];
}

static NSString *QQLocateContainer(NSMutableString *log) {
    return WCAppContainerFind(kQQContainerCacheKey, @[@[kQQPrefsRelative]], log);
}

static NSDictionary<NSString *, id> *QQReadPrefs(NSString *container) {
    NSData *data = [NSData dataWithContentsOfFile:QQPrefsPath(container)];
    if (!data.length) return nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    return [plist isKindOfClass:NSDictionary.class] ? plist : nil;
}

static NSString *QQCurrentAccountFromPrefs(NSDictionary<NSString *, id> *prefs) {
    for (NSString *key in @[@"msgListSnapshotUin", @"GuildPostLaunchLastLoginUinKey"]) {
        NSString *uin = QQDigitsString(prefs[key]);
        if (uin.length) return uin;
    }
    return nil;
}

#pragma mark - NSKeyedArchiver（读取 QQ 账号资料）

static uint32_t QQArchiveUIDValue(id object) {
    static uint32_t (*getValue)(const void *) = NULL;
    static uint64_t (*getType)(void) = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen(nil, RTLD_LAZY);
        getValue = dlsym(handle, "_CFKeyedArchiverUIDGetValue");
        getType = dlsym(handle, "_CFKeyedArchiverUIDGetTypeID");
    });
    if (!getValue || !getType || !object) return UINT32_MAX;
    if (CFGetTypeID((__bridge CFTypeRef)object) != getType()) return UINT32_MAX;
    return getValue((__bridge const void *)object);
}

static id QQArchiveResolve(id object, NSArray *objects, int depth) {
    if (!object || depth > 8) return nil;
    uint32_t index = QQArchiveUIDValue(object);
    if (index != UINT32_MAX) {
        if (index < objects.count) return QQArchiveResolve(objects[index], objects, depth + 1);
        return nil;
    }
    return object;
}

/// accountInfo.data 是 NSKeyedArchiver 归档的账号资料对象，取 _loginAccount/_uin 与 _nick。
static NSDictionary<NSString *, NSString *> *QQReadAccountInfo(NSData *data) {
    if (!data.length) return nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if (![plist isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *root = plist;
    NSArray *objects = [root[@"$objects"] isKindOfClass:NSArray.class] ? root[@"$objects"] : nil;
    NSDictionary *top = [root[@"$top"] isKindOfClass:NSDictionary.class] ? root[@"$top"] : nil;
    if (!objects || !top) return nil;
    id object = QQArchiveResolve(top[@"root"], objects, 0);
    if (![object isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *dict = object;

    NSString *uin = nil;
    for (NSString *key in @[@"_loginAccount", @"_uin"]) {
        id value = QQArchiveResolve(dict[key], objects, 0);
        NSString *digits = QQDigitsString(value);
        if (digits.length) {
            uin = digits;
            break;
        }
    }
    if (!uin.length) return nil;
    NSString *nickname = @"";
    id nick = QQArchiveResolve(dict[@"_nick"], objects, 0);
    if ([nick isKindOfClass:NSString.class]) {
        NSString *value = (NSString *)nick;
        if (![value isEqualToString:@"$null"]) nickname = value;
    }
    return @{@"uin": uin, @"nickname": nickname};
}

static NSArray<NSDictionary<NSString *, NSString *> *> *QQListAccounts(NSString *container,
                                                                       NSDictionary<NSString *, id> *prefs,
                                                                       NSMutableString *log) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *documents = [container stringByAppendingPathComponent:@"Documents"];
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:documents error:NULL];
    NSMutableArray<NSDictionary *> *records = [NSMutableArray array];
    for (NSString *name in entries) {
        if (!QQDigitsString(name).length) continue;
        NSString *accountDir = [documents stringByAppendingPathComponent:name];
        NSString *infoPath = [accountDir stringByAppendingPathComponent:@"accountInfo.data"];
        NSDictionary *info = QQReadAccountInfo([NSData dataWithContentsOfFile:infoPath]);
        NSString *uin = QQDigitsString(info[@"uin"]) ?: name;
        NSString *storagePath = QQStoragePath(container, uin);
        if (![fm fileExistsAtPath:storagePath]) continue;
        NSDictionary *attrs = [fm attributesOfItemAtPath:infoPath error:NULL];
        NSDate *date = attrs[NSFileModificationDate] ?: [NSDate distantPast];
        NSString *nickname = info[@"nickname"] ?: @"";
        [records addObject:@{
            @"uin": uin,
            @"nickname": nickname,
            @"label": nickname.length ? nickname : uin,
            @"detail": nickname.length ? [NSString stringWithFormat:NSLocalizedString(@"QQ 号：%@", nil), uin] : @"",
            @"mtime": date,
        }];
    }

    NSString *current = QQCurrentAccountFromPrefs(prefs);
    if (current.length) {
        BOOL present = NO;
        for (NSDictionary *item in records) if ([item[@"uin"] isEqualToString:current]) { present = YES; break; }
        if (!present && [fm fileExistsAtPath:QQStoragePath(container, current)]) {
            [records addObject:@{
                @"uin": current,
                @"nickname": @"",
                @"label": current,
                @"detail": @"",
                @"mtime": [NSDate distantPast],
            }];
        }
    }

    [records sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL ac = [a[@"uin"] isEqualToString:current];
        BOOL bc = [b[@"uin"] isEqualToString:current];
        if (ac != bc) return ac ? NSOrderedAscending : NSOrderedDescending;
        return [b[@"mtime"] compare:a[@"mtime"]];
    }];

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *accounts = [NSMutableArray array];
    for (NSDictionary *item in records) {
        [accounts addObject:@{
            @"uin": item[@"uin"],
            @"nickname": item[@"nickname"],
            @"label": item[@"label"],
            @"detail": item[@"detail"],
        }];
        [log appendFormat:@"QQ 账号：%@（昵称：%@）\n", item[@"uin"], [(NSString *)item[@"nickname"] length] ? item[@"nickname"] : @"-"];
    }
    return accounts;
}

static NSString *QQSelectAccount(NSArray<NSDictionary<NSString *, NSString *> *> *accounts,
                                 NSString *preferredUIN,
                                 NSDictionary<NSString *, id> *prefs) {
    if (!accounts.count) return nil;
    if (preferredUIN.length) {
        for (NSDictionary *item in accounts) {
            if ([item[@"uin"] isEqualToString:preferredUIN]) return preferredUIN;
        }
    }
    NSString *current = QQCurrentAccountFromPrefs(prefs);
    if (current.length) {
        for (NSDictionary *item in accounts) {
            if ([item[@"uin"] isEqualToString:current]) return current;
        }
    }
    return accounts.firstObject[@"uin"];
}

#pragma mark - MMKV 读写

typedef struct {
    BOOL valid;
    uint32_t actualSize;
    BOOL hasTarget;
    NSUInteger targetValueOffset;
    NSUInteger targetValueLength;
    NSUInteger targetEntryOffset;
    NSUInteger targetEntryLength;
    BOOL lastEntryIsTarget;
} QQMMKVState;

/// 解析 UnitedConfig 的 MMKV 主文件：
/// [0:4] actualSize（LE）；数据区从 offset 4 开始，先是一个 varint 项大小占位，
/// 之后为重复的 keyLen/key/valueLen/value；同 key 后出现的覆盖先出现的。
static BOOL QQParseMMKV(NSData *data, QQMMKVState *state) {
    memset(state, 0, sizeof(*state));
    const uint8_t *bytes = data.bytes;
    NSUInteger length = data.length;
    if (length < 8) return NO;
    uint32_t actual = 0;
    memcpy(&actual, bytes, 4);
    if ((uint64_t)actual + 4 > length) return NO;
    NSUInteger end = 4 + (NSUInteger)actual;
    NSUInteger offset = 4;
    if (actual > 0) {
        uint64_t itemSize = 0;
        if (!QQReadVarint(bytes, end, &offset, &itemSize)) return NO;
    }
    NSData *target = [kQQGrayKey dataUsingEncoding:NSUTF8StringEncoding];
    while (offset < end) {
        NSUInteger entryStart = offset;
        uint64_t keyLength = 0, valueLength = 0;
        if (!QQReadVarint(bytes, end, &offset, &keyLength) ||
            keyLength == 0 || keyLength > 4096 || keyLength > end - offset) return NO;
        BOOL isTarget = (keyLength == target.length &&
                         memcmp(bytes + offset, target.bytes, (size_t)keyLength) == 0);
        offset += (NSUInteger)keyLength;
        if (!QQReadVarint(bytes, end, &offset, &valueLength) || valueLength > end - offset) return NO;
        NSUInteger valueOffset = offset;
        offset += (NSUInteger)valueLength;
        if (isTarget) {
            state->hasTarget = YES;
            state->targetValueOffset = valueOffset;
            state->targetValueLength = (NSUInteger)valueLength;
            state->targetEntryOffset = entryStart;
            state->targetEntryLength = offset - entryStart;
            state->lastEntryIsTarget = YES;
        } else {
            state->lastEntryIsTarget = NO;
        }
    }
    if (offset != end) return NO;
    state->valid = YES;
    state->actualSize = actual;
    return YES;
}

static BOOL QQReadGrayState(NSString *storagePath, QQMMKVState *state, BOOL *exists,
                            BOOL *enabled, NSData *__autoreleasing *rawValue, NSMutableString *log) {
    NSData *data = [NSData dataWithContentsOfFile:storagePath options:NSDataReadingMappedIfSafe error:NULL];
    if (!data.length) {
        [log appendFormat:@"读取失败：%@\n", storagePath];
        return NO;
    }
    if (!QQParseMMKV(data, state)) {
        [log appendString:@"MMKV 配置格式无法解析。\n"];
        return NO;
    }
    *exists = state->hasTarget;
    *enabled = NO;
    if (rawValue) *rawValue = nil;
    if (state->hasTarget) {
        if (rawValue) {
            *rawValue = [data subdataWithRange:NSMakeRange(state->targetValueOffset, state->targetValueLength)];
        }
        *enabled = state->targetValueLength == 1 &&
                   ((const uint8_t *)data.bytes)[state->targetValueOffset] != 0;
    }
    return YES;
}

static BOOL QQApplyPref(NSString *prefsPath, NSString *uin, BOOL shouldExist, BOOL value,
                        NSMutableString *log) {
    NSData *data = [NSData dataWithContentsOfFile:prefsPath];
    if (!data.length) {
        [log appendString:@"读取 QQ 偏好设置失败。\n"];
        return NO;
    }
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:NSPropertyListMutableContainersAndLeaves
                                                           format:NULL
                                                            error:NULL];
    if (![plist isKindOfClass:NSMutableDictionary.class]) {
        [log appendString:@"QQ 偏好设置不是有效的字典 plist。\n"];
        return NO;
    }
    NSMutableDictionary *prefs = plist;
    NSString *key = [kQQPrefPrefix stringByAppendingString:uin];
    if (shouldExist) prefs[key] = @(value);
    else [prefs removeObjectForKey:key];

    NSData *out = [NSPropertyListSerialization dataWithPropertyList:prefs
                                                             format:NSPropertyListBinaryFormat_v1_0
                                                            options:0
                                                              error:NULL];
    NSError *error = nil;
    if (!out.length || ![out writeToFile:prefsPath options:NSDataWritingAtomic error:&error]) {
        [log appendFormat:@"写入 QQ 偏好设置失败：%@\n", error.localizedDescription ?: @"未知错误"];
        return NO;
    }
    return YES;
}

/// 修改 UnitedConfig MMKV 中 qq_liquid_glass_enabled_key_switch 的值，并同步重算 .crc 元数据。
/// enabled=YES：有则改为 true，无则追加一条 true 项。
/// enabled=NO ：根据首次开启前的记录还原；没有记录时把开关置为 false。
static BOOL QQSetGrayMMKV(NSString *storagePath, NSString *crcPath, BOOL enabled,
                          NSDictionary *record, NSMutableString *log) {
    NSData *data = [NSData dataWithContentsOfFile:storagePath options:NSDataReadingMappedIfSafe error:NULL];
    if (!data.length) {
        [log appendFormat:@"读取 QQ MMKV 文件失败：%@\n", storagePath];
        return NO;
    }
    QQMMKVState state;
    if (!QQParseMMKV(data, &state)) {
        [log appendString:@"QQ MMKV 文件无法解析，已取消写入。\n"];
        return NO;
    }
    const uint8_t *bytes = data.bytes;
    NSUInteger fileLength = data.length;

    int fd = open(storagePath.fileSystemRepresentation, O_RDWR);
    if (fd < 0) {
        [log appendFormat:@"打开 QQ MMKV 文件失败：errno=%d\n", errno];
        return NO;
    }
    int cfd = open(crcPath.fileSystemRepresentation, O_RDWR);
    if (cfd < 0) {
        [log appendFormat:@"打开 QQ MMKV 校验文件失败：errno=%d\n", errno];
        close(fd);
        return NO;
    }

    BOOL ok = YES;
    uint8_t meta[40] = {0};
    if (pread(cfd, meta, sizeof(meta), 0) != (ssize_t)sizeof(meta)) {
        [log appendString:@"读取 QQ MMKV 校验信息失败。\n"];
        ok = NO;
    }
    uint32_t metaVersion = 0;
    if (ok) memcpy(&metaVersion, meta + 4, 4);
    if (ok && metaVersion < 3) {
        [log appendFormat:@"QQ MMKV 元数据版本过旧（%u）。\n", metaVersion];
        ok = NO;
    }

    uint32_t newActual = state.actualSize;
    BOOL sizeChanged = NO;
    NSUInteger zeroOffset = 0, zeroLength = 0;

    if (ok && enabled) {
        if (state.hasTarget) {
            if (state.targetValueLength != 1) {
                [log appendString:@"QQ 灰度配置值格式不支持。\n"];
                ok = NO;
            } else if (bytes[state.targetValueOffset] != 1) {
                uint8_t value = 1;
                if (!QQPwriteAll(fd, &value, 1, (off_t)state.targetValueOffset)) {
                    [log appendFormat:@"写入 QQ MMKV 失败：errno=%d\n", errno];
                    ok = NO;
                }
            }
        } else {
            NSData *keyData = [kQQGrayKey dataUsingEncoding:NSUTF8StringEncoding];
            uint8_t entry[64];
            NSUInteger p = 0;
            p += QQWriteVarint(entry + p, keyData.length);
            memcpy(entry + p, keyData.bytes, keyData.length);
            p += keyData.length;
            p += QQWriteVarint(entry + p, 1);
            entry[p++] = 1;
            NSUInteger entryOffset = 4 + state.actualSize;
            if (entryOffset + p > fileLength) {
                NSUInteger newCap = ((entryOffset + p + 4095) / 4096) * 4096;
                if (ftruncate(fd, (off_t)newCap) != 0) {
                    [log appendFormat:@"扩展 QQ MMKV 文件失败：errno=%d\n", errno];
                    ok = NO;
                }
            }
            if (ok && !QQPwriteAll(fd, entry, p, (off_t)entryOffset)) {
                [log appendFormat:@"追加 QQ MMKV 配置失败：errno=%d\n", errno];
                ok = NO;
            }
            if (ok) {
                newActual = state.actualSize + (uint32_t)p;
                sizeChanged = YES;
            }
        }
    } else if (ok) {
        if (record) {
            BOOL grayExisted = [record[@"grayExisted"] boolValue];
            if (grayExisted) {
                NSData *original = record[@"grayValue"];
                if (![original isKindOfClass:NSData.class]) {
                    [log appendString:@"原始 QQ 灰度配置记录损坏。\n"];
                    ok = NO;
                } else if (!state.hasTarget) {
                    [log appendString:@"QQ 灰度配置不存在，无法还原。\n"];
                    ok = NO;
                } else if (original.length != state.targetValueLength) {
                    [log appendString:@"QQ 灰度配置长度已变化，无法安全还原。\n"];
                    ok = NO;
                } else if (original.length > 0 &&
                           memcmp(bytes + state.targetValueOffset, original.bytes, original.length) != 0) {
                    if (!QQPwriteAll(fd, original.bytes, original.length, (off_t)state.targetValueOffset)) {
                        [log appendFormat:@"还原 QQ MMKV 配置失败：errno=%d\n", errno];
                        ok = NO;
                    }
                }
            } else {
                NSNumber *originalSizeNumber = record[@"originalActualSize"];
                if (![originalSizeNumber isKindOfClass:NSNumber.class]) {
                    [log appendString:@"原始 QQ MMKV 大小记录损坏。\n"];
                    ok = NO;
                } else {
                    uint32_t originalSize = originalSizeNumber.unsignedIntValue;
                    if (!state.hasTarget) {
                        // 已经不存在，无需处理。
                    } else if (state.lastEntryIsTarget && state.targetValueLength == 1 &&
                               state.targetEntryOffset == 4 + originalSize &&
                               4 + state.actualSize == state.targetEntryOffset + state.targetEntryLength) {
                        newActual = originalSize;
                        sizeChanged = YES;
                        zeroOffset = 4 + newActual;
                        zeroLength = state.targetEntryLength;
                    } else if (state.targetValueLength == 1) {
                        uint8_t value = 0;
                        if (bytes[state.targetValueOffset] != 0 &&
                            !QQPwriteAll(fd, &value, 1, (off_t)state.targetValueOffset)) {
                            [log appendFormat:@"关闭 QQ MMKV 配置失败：errno=%d\n", errno];
                            ok = NO;
                        }
                    } else {
                        [log appendString:@"QQ 灰度配置值格式不支持。\n"];
                        ok = NO;
                    }
                }
            }
        } else if (state.hasTarget) {
            if (state.targetValueLength != 1) {
                [log appendString:@"QQ 灰度配置值格式不支持。\n"];
                ok = NO;
            } else if (bytes[state.targetValueOffset] != 0) {
                uint8_t value = 0;
                if (!QQPwriteAll(fd, &value, 1, (off_t)state.targetValueOffset)) {
                    [log appendFormat:@"关闭 QQ MMKV 配置失败：errno=%d\n", errno];
                    ok = NO;
                }
            }
        }
    }

    if (ok && sizeChanged) {
        if (!QQPwriteAll(fd, &newActual, 4, 0)) {
            [log appendFormat:@"更新 QQ MMKV 大小失败：errno=%d\n", errno];
            ok = NO;
        }
    }

    uint32_t crc = 0;
    if (ok) {
        if (newActual > 0) {
            uint8_t *buffer = malloc(newActual);
            if (!buffer) {
                ok = NO;
            } else {
                if (pread(fd, buffer, newActual, 4) != (ssize_t)newActual) {
                    [log appendString:@"读取 QQ MMKV 数据区失败。\n"];
                    ok = NO;
                } else {
                    crc = QQCRC32(buffer, newActual);
                }
                free(buffer);
            }
        }
    }
    if (ok) {
        if (!QQPwriteAll(cfd, &crc, 4, 0) || !QQPwriteAll(cfd, &newActual, 4, 28)) {
            [log appendFormat:@"更新 QQ MMKV 校验文件失败：errno=%d\n", errno];
            ok = NO;
        }
    }
    if (ok && zeroLength > 0 && zeroLength <= 64) {
        uint8_t zeros[64] = {0};
        QQPwriteAll(fd, zeros, zeroLength, (off_t)zeroOffset);
    }
    if (ok) {
        fsync(fd);
        fsync(cfd);
    }
    close(fd);
    close(cfd);
    return ok;
}

static NSDictionary<NSString *, NSString *> *QQAccountNamed(NSArray<NSDictionary<NSString *, NSString *> *> *accounts,
                                                            NSString *uin) {
    for (NSDictionary *item in accounts) {
        if ([item[@"uin"] isEqualToString:uin]) return item;
    }
    return nil;
}

#pragma mark - 对外接口

NSDictionary<NSString *, id> *WQQGlassStatus(NSString *preferredUIN, NSString **diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSDictionary *unavailable = @{@"available": @NO, @"enabled": @NO, @"account": @"",
                                  @"nickname": @"", @"accounts": @[]};
    NSString *container = QQLocateContainer(log);
    if (!container.length) {
        [log appendString:@"未找到 QQ 数据容器（QQ 可能未安装或从未登录）。\n"];
        if (diagnostic) *diagnostic = log;
        return unavailable;
    }
    NSDictionary<NSString *, id> *prefs = QQReadPrefs(container);
    if (!prefs) {
        [log appendString:@"读取 QQ 偏好设置失败（QQ 可能尚未登录）。\n"];
        if (diagnostic) *diagnostic = log;
        return unavailable;
    }
    NSArray<NSDictionary<NSString *, NSString *> *> *accounts = QQListAccounts(container, prefs, log);
    NSString *uin = QQSelectAccount(accounts, preferredUIN, prefs);
    if (!uin.length) {
        [log appendString:@"未识别到已登录的 QQ 账号。\n"];
        if (diagnostic) *diagnostic = log;
        return unavailable;
    }
    NSDictionary<NSString *, NSString *> *info = QQAccountNamed(accounts, uin);
    NSString *storagePath = QQStoragePath(container, uin);
    NSString *crcPath = [storagePath stringByAppendingString:@".crc"];
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:storagePath] || ![fm fileExistsAtPath:crcPath]) {
        [log appendFormat:@"未找到 QQ 账号 %@ 的 UnitedConfig 文件。\n", uin];
        if (diagnostic) *diagnostic = log;
        return unavailable;
    }
    QQMMKVState state;
    BOOL grayExists = NO, grayEnabled = NO;
    if (!QQReadGrayState(storagePath, &state, &grayExists, &grayEnabled, NULL, log)) {
        if (diagnostic) *diagnostic = log;
        return unavailable;
    }
    NSString *prefKey = [kQQPrefPrefix stringByAppendingString:uin];
    BOOL prefEnabled = [prefs[prefKey] isKindOfClass:NSNumber.class] && [prefs[prefKey] boolValue];
    BOOL enabled = prefEnabled && grayEnabled;
    [log appendFormat:@"QQ 容器：%@\n所选账号：%@\n偏好开关：%@，灰度配置：%@（存在：%@）\n",
     container, uin, prefEnabled ? @"开" : @"关", grayEnabled ? @"开" : @"关", grayExists ? @"是" : @"否"];
    if (diagnostic) *diagnostic = log;
    return @{
        @"available": @YES,
        @"enabled": @(enabled),
        @"account": uin,
        @"nickname": info[@"nickname"] ?: @"",
        @"accounts": accounts,
    };
}

BOOL WQQGlassSetEnabled(NSString *uin, BOOL enabled, NSString **diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSString *container = QQLocateContainer(log);
    if (!container.length) {
        [log appendString:@"未找到 QQ 数据容器。\n"];
        if (diagnostic) *diagnostic = log;
        return NO;
    }
    NSDictionary<NSString *, id> *prefs = QQReadPrefs(container);
    if (!prefs) {
        [log appendString:@"读取 QQ 偏好设置失败。\n"];
        if (diagnostic) *diagnostic = log;
        return NO;
    }
    NSArray<NSDictionary<NSString *, NSString *> *> *accounts = QQListAccounts(container, prefs, log);
    NSString *targetUIN = QQSelectAccount(accounts, uin, prefs);
    if (!targetUIN.length) {
        [log appendString:@"未识别到已登录的 QQ 账号。\n"];
        if (diagnostic) *diagnostic = log;
        return NO;
    }
    NSDictionary<NSString *, NSString *> *info = QQAccountNamed(accounts, targetUIN);
    NSString *prefsPath = QQPrefsPath(container);
    NSString *prefKey = [kQQPrefPrefix stringByAppendingString:targetUIN];
    id prefObject = prefs[prefKey];
    BOOL currentPrefExisted = prefObject != nil;
    BOOL currentPrefValue = [prefObject isKindOfClass:NSNumber.class] && [prefObject boolValue];

    NSString *storagePath = QQStoragePath(container, targetUIN);
    NSString *crcPath = [storagePath stringByAppendingString:@".crc"];
    QQMMKVState state;
    BOOL grayExisted = NO, grayEnabled = NO;
    NSData *grayValue = nil;
    if (!QQReadGrayState(storagePath, &state, &grayExisted, &grayEnabled, &grayValue, log)) {
        if (diagnostic) *diagnostic = log;
        return NO;
    }

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *recordKey = [kQQRecordPrefix stringByAppendingString:targetUIN];
    NSDictionary *record = [defaults dictionaryForKey:recordKey];

    BOOL ok = NO;
    if (enabled) {
        NSDictionary *newRecord = record;
        if (!newRecord) {
            NSMutableDictionary *entry = [NSMutableDictionary dictionary];
            entry[@"prefExisted"] = @(currentPrefExisted);
            entry[@"prefValue"] = @(currentPrefValue);
            entry[@"grayExisted"] = @(grayExisted);
            if (grayExisted) {
                if (grayValue) entry[@"grayValue"] = grayValue;
            } else {
                entry[@"originalActualSize"] = @(state.actualSize);
            }
            newRecord = entry;
        }
        BOOL prefOk = QQApplyPref(prefsPath, targetUIN, YES, YES, log);
        if (!prefOk) {
            if (diagnostic) *diagnostic = log;
            return NO;
        }
        ok = QQSetGrayMMKV(storagePath, crcPath, YES, nil, log);
        if (!ok) {
            QQApplyPref(prefsPath, targetUIN, currentPrefExisted, currentPrefValue, log);
        } else {
            if (!record) [defaults setObject:newRecord forKey:recordKey];
            [log appendFormat:@"QQ 账号 %@ 液态玻璃已开启。\n", targetUIN];
        }
    } else {
        BOOL targetPrefExisted = record ? [record[@"prefExisted"] boolValue] : YES;
        BOOL targetPrefValue = record ? [record[@"prefValue"] boolValue] : NO;
        BOOL prefOk = QQApplyPref(prefsPath, targetUIN, targetPrefExisted, targetPrefValue, log);
        if (!prefOk) {
            if (diagnostic) *diagnostic = log;
            return NO;
        }
        ok = QQSetGrayMMKV(storagePath, crcPath, NO, record, log);
        if (!ok) {
            QQApplyPref(prefsPath, targetUIN, currentPrefExisted, currentPrefValue, log);
        } else {
            if (record) [defaults removeObjectForKey:recordKey];
            [log appendFormat:@"QQ 账号 %@（昵称：%@）液态玻璃已关闭。\n",
             targetUIN, info[@"nickname"].length ? info[@"nickname"] : @"-"];
        }
    }
    if (diagnostic) *diagnostic = log;
    return ok;
}
