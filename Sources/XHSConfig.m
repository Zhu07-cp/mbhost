//
//  XHSConfig.m
//  小红书配置中心 MMKV / NSKeyedArchiver 编解码。
//  MMKV 读写格式参考 RedGlassSwitch（GPL-3.0）。
//

#import "XHSConfig.h"
#import <zlib.h>

static NSError *XHSKVError(NSString *text) {
    return [NSError errorWithDomain:@"XHSConfig.MMKV" code:1
                           userInfo:@{NSLocalizedDescriptionKey: text}];
}

static uint32_t XHSU32(NSData *data, NSUInteger at) {
    uint32_t value;
    memcpy(&value, (const uint8_t *)data.bytes + at, 4);
    return CFSwapInt32LittleToHost(value);
}

static void XHSPut32(NSMutableData *data, NSUInteger at, uint32_t value) {
    value = CFSwapInt32HostToLittle(value);
    [data replaceBytesInRange:NSMakeRange(at, 4) withBytes:&value];
}

static BOOL XHSVarint(NSData *data, NSUInteger *position, uint32_t *value) {
    uint32_t result = 0;
    const uint8_t *bytes = data.bytes;
    for (unsigned int shift = 0; shift <= 28; shift += 7) {
        if (*position >= data.length) return NO;
        uint8_t byte = bytes[(*position)++];
        if (shift == 28 && byte > 15) return NO;
        result |= (uint32_t)(byte & 127) << shift;
        if (!(byte & 128)) {
            *value = result;
            return YES;
        }
    }
    return NO;
}

static void XHSAppendVarint(NSMutableData *data, uint32_t value) {
    do {
        uint8_t byte = value & 127;
        value >>= 7;
        if (value) byte |= 128;
        [data appendBytes:&byte length:1];
    } while (value);
}

@implementation XHSConfigCodec

+ (nullable NSDictionary<NSString *, NSData *> *)decodeMMKV:(NSData *)data
                                                        crc:(NSData *)crc
                                                      error:(NSError **)error {
    NSString *failure = nil;
    if (data.length < 8 || data.length > 32 * 1024 * 1024 || crc.length < 112 || crc.length > 65536) {
        failure = @"MMKV 文件大小不受支持";
    }
    if (!failure && XHSU32(crc, 4) != 3) failure = @"仅支持已验证的 MMKV v3";
    uint32_t size = failure ? 0 : XHSU32(data, 0);
    if (!failure && (size < 1 || size > data.length - 4 || XHSU32(crc, 28) != size)) {
        failure = @"MMKV 长度或元数据不一致";
    }
    NSData *payload = failure ? nil : [data subdataWithRange:NSMakeRange(4, size)];
    if (!failure && (uint32_t)crc32(0, payload.bytes, (uInt)payload.length) != XHSU32(crc, 0)) {
        failure = @"MMKV CRC 不匹配，请先彻底退出小红书";
    }
    if (failure) {
        if (error) *error = XHSKVError(failure);
        return nil;
    }
    NSUInteger position = 0;
    uint32_t ignored = 0;
    if (!XHSVarint(payload, &position, &ignored)) {
        if (error) *error = XHSKVError(@"MMKV 容器头无效");
        return nil;
    }
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    NSUInteger count = 0;
    BOOL valid = YES;
    while (position < payload.length) {
        uint32_t keySize = 0, valueSize = 0;
        if (++count > 200000 ||
            !XHSVarint(payload, &position, &keySize) ||
            !keySize || keySize > 4096 || keySize > payload.length - position) {
            valid = NO;
            break;
        }
        NSString *key = [[NSString alloc] initWithData:[payload subdataWithRange:NSMakeRange(position, keySize)]
                                              encoding:NSUTF8StringEncoding];
        position += keySize;
        if (!key || !XHSVarint(payload, &position, &valueSize) || valueSize > payload.length - position) {
            valid = NO;
            break;
        }
        if (valueSize) {
            values[key] = [payload subdataWithRange:NSMakeRange(position, valueSize)];
        } else {
            [values removeObjectForKey:key];
        }
        position += valueSize;
    }
    if (!valid || position != payload.length || count > 200000) {
        if (error) *error = XHSKVError(@"MMKV 结构解析失败，拒绝写入");
        return nil;
    }
    return values;
}

+ (nullable NSArray<NSData *> *)encodeMMKV:(NSDictionary<NSString *, NSData *> *)values
                                   oldData:(NSData *)oldData
                                    oldCRC:(NSData *)oldCRC
                                     error:(NSError **)error {
    if (![self decodeMMKV:oldData crc:oldCRC error:error]) return nil;
    if (XHSU32(oldCRC, 8) == UINT32_MAX) {
        if (error) *error = XHSKVError(@"MMKV 序列号溢出");
        return nil;
    }
    NSMutableData *payload = [NSMutableData data];
    XHSAppendVarint(payload, 0xFFFFFF);
    for (NSString *key in [[values allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSData *name = [key dataUsingEncoding:NSUTF8StringEncoding];
        NSData *value = values[key];
        if (!name.length || name.length > 4096 || ![value isKindOfClass:NSData.class] ||
            !value.length || value.length > UINT32_MAX) {
            if (error) *error = XHSKVError(@"无效的 MMKV 键或数据");
            return nil;
        }
        XHSAppendVarint(payload, (uint32_t)name.length);
        [payload appendData:name];
        XHSAppendVarint(payload, (uint32_t)value.length);
        [payload appendData:value];
    }
    if (payload.length + 4 > oldData.length) {
        if (error) *error = XHSKVError(@"MMKV 容量不足，拒绝调整原文件容量");
        return nil;
    }
    NSMutableData *output = [NSMutableData dataWithLength:oldData.length];
    [output replaceBytesInRange:NSMakeRange(4, payload.length) withBytes:payload.bytes];
    XHSPut32(output, 0, (uint32_t)payload.length);
    NSMutableData *metadata = [oldCRC mutableCopy];
    uint32_t digest = (uint32_t)crc32(0, payload.bytes, (uInt)payload.length);
    if (XHSU32(oldCRC, 104) == XHSU32(oldData, 0) && XHSU32(oldCRC, 108) == XHSU32(oldCRC, 0)) {
        XHSPut32(metadata, 104, (uint32_t)payload.length);
        XHSPut32(metadata, 108, digest);
    }
    XHSPut32(metadata, 0, digest);
    XHSPut32(metadata, 8, XHSU32(oldCRC, 8) + 1);
    XHSPut32(metadata, 28, (uint32_t)payload.length);
    XHSPut32(metadata, 32, (uint32_t)payload.length);
    XHSPut32(metadata, 36, digest);
    NSDictionary *roundtrip = [self decodeMMKV:output crc:metadata error:error];
    if (![roundtrip isEqualToDictionary:values]) {
        if (error) *error = XHSKVError(@"MMKV 写入前往返校验失败");
        return nil;
    }
    return @[output, metadata];
}

+ (nullable NSArray<NSString *> *)modelArrayFromArchive:(NSData *)encoded
                                                  error:(NSError **)error {
    if (!encoded.length) return @[];
    NSSet *classes = [NSSet setWithObjects:NSArray.class, NSMutableArray.class,
                      NSString.class, NSMutableString.class, nil];
    id array = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:encoded error:error];
    if (![array isKindOfClass:NSArray.class]) {
        if (error) *error = XHSKVError(@"机型列表不是已验证的 NSArray 编码");
        return nil;
    }
    return array;
}

+ (nullable NSData *)archiveModelArray:(NSArray<NSString *> *)models
                                 error:(NSError **)error {
    return [NSKeyedArchiver archivedDataWithRootObject:models
                                requiringSecureCoding:NO
                                                error:error];
}

@end
