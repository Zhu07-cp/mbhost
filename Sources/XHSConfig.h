//
//  XHSConfig.h
//  小红书配置中心 MMKV / NSKeyedArchiver 编解码。
//  MMKV 读写格式参考 RedGlassSwitch（GPL-3.0）。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface XHSConfigCodec : NSObject

/// 解码 MMKV v3 数据并用 .crc 校验；返回 key -> 原始 value 字节。
+ (nullable NSDictionary<NSString *, NSData *> *)decodeMMKV:(NSData *)data
                                                        crc:(NSData *)crc
                                                      error:(NSError **)error
    NS_SWIFT_NAME(decodeMMKV(_:crc:));

/// 编码 MMKV v3 数据与 .crc；不调整原文件容量。
+ (nullable NSArray<NSData *> *)encodeMMKV:(NSDictionary<NSString *, NSData *> *)values
                                   oldData:(NSData *)oldData
                                    oldCRC:(NSData *)oldCRC
                                     error:(NSError **)error
    NS_SWIFT_NAME(encodeMMKV(_:oldData:oldCRC:));

/// 解码 ios_device_foldable_arr 的 NSKeyedArchiver 数组。
+ (nullable NSArray<NSString *> *)modelArrayFromArchive:(NSData *)encoded
                                                  error:(NSError **)error
    NS_SWIFT_NAME(modelArray(fromArchive:));

/// 编码 ios_device_foldable_arr 的 NSKeyedArchiver 数组。
+ (nullable NSData *)archiveModelArray:(NSArray<NSString *> *)models
                                 error:(NSError **)error
    NS_SWIFT_NAME(archiveModelArray(_:));

@end

NS_ASSUME_NONNULL_END
