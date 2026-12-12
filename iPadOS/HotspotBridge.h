// HotspotBridge — приватный Instant Hotspot API (Sharing.framework,
// SFRemoteHotspotSession) для iPadOS. Весь приватный код — здесь.
// Подключение к сети делает Swift-часть через NEHotspotConfiguration.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface HotspotBridge : NSObject

/// Найти iPhone по Bluetooth за `seconds` секунд. Вызывается на главном потоке.
+ (void)listDevicesFor:(NSTimeInterval)seconds
            completion:(void (^)(NSArray<NSString *> *names, NSString * _Nullable error))completion;

/// Найти `target` (пусто = первый найденный) и разбудить его хотспот.
/// completion: ssid+пароль при успехе, иначе error. Вызывается на главном потоке.
+ (void)wakeTarget:(NSString *)target
           timeout:(NSTimeInterval)timeout
               log:(nullable void (^)(NSString *line))log
        completion:(void (^)(NSString * _Nullable ssid, NSString * _Nullable password, NSString * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
