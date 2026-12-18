//
//  QQGlass.h
//  QQ 液态玻璃开关：读取多账号并读写 QQ 本地偏好与 UnitedConfig MMKV 配置。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 查询 QQ 液态玻璃状态与账号列表。
/// preferredUIN 可为空或 nil，表示优先选择该 QQ 号；否则使用当前登录账号/首个可用账号。
/// 返回字典：
///   available  NSNumber(BOOL) 是否检测到已登录的 QQ 且配置可读写
///   enabled    NSNumber(BOOL) 所选账号当前是否开启（偏好开关与灰度配置均为真）
///   account    NSString 所选 QQ 号
///   nickname   NSString 所选账号昵称（可能为空）
///   accounts   NSArray<NSDictionary> 每个账号包含 uin / nickname / label / detail
/// diagnostic 可选，输出定位与解析结果。
NSDictionary<NSString *, id> *WQQGlassStatus(NSString *_Nullable preferredUIN,
                                             NSString *_Nullable *_Nullable diagnostic);

/// 写入或还原指定 QQ 账号的液态玻璃配置。会修改：
///   Library/Preferences/com.tencent.mqq.plist 中的 qq_liquid_glass_enabled_<uin>；
///   Documents/mmkv/<uin>_mmkv.UnitedConfig.storage 中的 qq_liquid_glass_enabled_key_switch
///   及其 .crc 校验元数据。
/// 必须在后台线程调用。返回 YES 表示成功。
BOOL WQQGlassSetEnabled(NSString *uin, BOOL enabled, NSString *_Nullable *_Nullable diagnostic);

NS_ASSUME_NONNULL_END
