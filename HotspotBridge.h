// HotspotBridge — тонкая обёртка над приватным системным API Instant Hotspot.
//
// Использует класс SFRemoteHotspotSession из приватного фреймворка
// /System/Library/PrivateFrameworks/Sharing.framework — тот самый механизм,
// которым пользуется меню Wi-Fi: по Bluetooth LE будит Личный хотспот iPhone
// с тем же Apple ID и возвращает живые SSID + пароль.
//
// Весь приватный API изолирован здесь. Swift-часть только вызывает этот класс,
// получает SSID/пароль и подключается обычным networksetup.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface HotspotBridge : NSObject

/// Есть ли на этой macOS класс SFRemoteHotspotSession.
+ (BOOL)apiAvailable;

/// Разбудить хотспот по Bluetooth и получить креды.
/// targetName — имя устройства (пусто = первое найденное).
/// timeout — предел ожидания; maxAttempts — сколько раз пробовать пробуждение.
/// completion вызывается на главном потоке ровно один раз: либо (ssid, password, nil),
/// либо (nil, nil, error).
- (void)wakeTarget:(NSString *)targetName
           timeout:(NSTimeInterval)timeout
          attempts:(NSInteger)maxAttempts
        completion:(void (^)(NSString * _Nullable ssid,
                             NSString * _Nullable password,
                             NSString * _Nullable error))completion;

/// Диагностика: перечислить имена устройств, найденных за `seconds`.
/// completion вызывается на главном потоке один раз.
- (void)listDevicesFor:(NSTimeInterval)seconds
            completion:(void (^)(NSArray<NSString *> *names))completion;

/// Фоновый мониторинг: держать скан постоянно и сообщать, виден ли телефон.
/// onUpdate вызывается на главном потоке при каждом обновлении списка.
- (void)startMonitoring:(NSString *)targetName
               onUpdate:(void (^)(BOOL present, NSString * _Nullable name))onUpdate;
- (void)stopMonitoring;

@end

NS_ASSUME_NONNULL_END
