#import "HotspotBridge.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

static NSString *HKNormalize(NSString *s) {
    if (!s) return @"";
    NSArray *parts = [s.lowercaseString componentsSeparatedByCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [parts componentsJoinedByString:@""];
}

static NSString *HKDeviceName(id dev) {
    if (!dev) return @"";
    @try {
        id v = [dev valueForKey:@"deviceName"];
        if ([v isKindOfClass:NSString.class]) return v;
    } @catch (__unused NSException *e) {}
    return @"";
}

static BOOL HKLoadSharing(void) {
    static BOOL loaded = NO;
    if (!loaded) {
        loaded = dlopen("/System/Library/PrivateFrameworks/Sharing.framework/Sharing", RTLD_NOW) != NULL;
    }
    return NSClassFromString(@"SFRemoteHotspotSession") != nil;
}

@interface HotspotBridge ()
@property (nonatomic, strong) id session;
@property (nonatomic, copy) NSString *target;        // нормализованное имя; пусто = первое
@property (nonatomic, copy) NSArray *lastList;       // последний список устройств от делегата
@property (nonatomic, copy) void (^wakeDone)(NSString * _Nullable, NSString * _Nullable, NSString * _Nullable);
@property (nonatomic, copy) void (^listDone)(NSArray<NSString *> *);
@property (nonatomic, strong) NSMutableArray<NSString *> *seenNames;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL waking;                   // идёт enableHotspotForDevice
@property (nonatomic) int  wakeAttempts;
@property (nonatomic) BOOL listMode;
@end

@implementation HotspotBridge

+ (BOOL)apiAvailable {
    return HKLoadSharing();
}

#pragma mark - сессия

- (BOOL)startSession {
    if (!HKLoadSharing()) return NO;
    Class cls = NSClassFromString(@"SFRemoteHotspotSession");
    if (!cls) return NO;
    self.session = [cls new];
    if (!self.session) return NO;
    @try {
        [self.session setValue:self forKey:@"delegate"];
    } @catch (__unused NSException *e) {
        self.session = nil;
        return NO;
    }
    ((void(*)(id, SEL))objc_msgSend)(self.session, NSSelectorFromString(@"startBrowsing"));
    return YES;
}

// Перезапустить скан, не сбрасывая делегата (подхлёстывает обнаружение по BLE).
- (void)restartBrowse {
    if (!self.session) return;
    @try {
        SEL stop = NSSelectorFromString(@"stopBrowsing");
        if ([self.session respondsToSelector:stop]) {
            ((void(*)(id, SEL))objc_msgSend)(self.session, stop);
        }
        ((void(*)(id, SEL))objc_msgSend)(self.session, NSSelectorFromString(@"startBrowsing"));
    } @catch (__unused NSException *e) {}
}

- (void)stopSession {
    if (!self.session) return;
    @try {
        SEL stop = NSSelectorFromString(@"stopBrowsing");
        if ([self.session respondsToSelector:stop]) {
            ((void(*)(id, SEL))objc_msgSend)(self.session, stop);
        }
        [self.session setValue:nil forKey:@"delegate"];
    } @catch (__unused NSException *e) {}
    self.session = nil;
}

// периодический «пинок» скана, пока не закончили
- (void)scheduleKick {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (self.finished) return;
        if (!self.waking) [self restartBrowse];
        [self scheduleKick];
    });
}

#pragma mark - wake

- (void)finishWakeSSID:(NSString *)ssid pw:(NSString *)pw error:(NSString *)err {
    @synchronized (self) {
        if (self.finished) return;
        self.finished = YES;
    }
    void (^cb)(NSString *, NSString *, NSString *) = self.wakeDone;
    self.wakeDone = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self stopSession];
        if (cb) cb(ssid, pw, err);
    });
}

- (void)wakeTarget:(NSString *)targetName
           timeout:(NSTimeInterval)timeout
        completion:(void (^)(NSString * _Nullable, NSString * _Nullable, NSString * _Nullable))completion {
    self.target = HKNormalize(targetName);
    self.wakeDone = completion;
    self.finished = NO;
    self.waking = NO;
    self.wakeAttempts = 0;
    self.listMode = NO;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self startSession]) {
            [self finishWakeSSID:nil pw:nil error:@"SFRemoteHotspotSession недоступен на этой macOS"];
            return;
        }
        [self scheduleKick];
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self finishWakeSSID:nil pw:nil
                       error:@"устройство не отозвалось по Bluetooth (телефон не рекламирует хотспот)"];
    });
}

- (id)matchInList:(NSArray *)list {
    for (id d in list) {
        if (self.target.length == 0) return d;              // авто = первое
        NSString *n = HKNormalize(HKDeviceName(d));
        if (n.length > 0 && [n isEqualToString:self.target]) return d;
    }
    return nil;
}

// попытаться разбудить по текущему списку (главный поток)
- (void)tryWakeFromList {
    if (self.finished || self.waking) return;
    id dev = [self matchInList:self.lastList];
    if (!dev) return;

    self.waking = YES;
    self.wakeAttempts++;
    int thisAttempt = self.wakeAttempts;

    void (^wakeCB)(id, id, id, id) = ^(id a, id b, id c, id d) {
        NSString *ssid = [a isKindOfClass:NSString.class] ? a : nil;
        NSString *pw   = [b isKindOfClass:NSString.class] ? b : nil;
        if (ssid.length > 0) {
            [self finishWakeSSID:ssid pw:pw error:nil];
            return;
        }
        self.waking = NO;
        if (self.finished) return;
        NSError *e = [d isKindOfClass:NSError.class] ? d
                   : ([c isKindOfClass:NSError.class] ? c : nil);
        if (thisAttempt >= 3) {
            [self finishWakeSSID:nil pw:nil
                           error:(e.localizedDescription ?: @"телефон не отозвался после 3 попыток")];
            return;
        }
        // повтор через 3 сек: подхлестнём скан и попробуем снова
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (self.finished) return;
            [self restartBrowse];
            [self tryWakeFromList];
        });
    };

    ((void(*)(id, SEL, id, id))objc_msgSend)(
        self.session,
        NSSelectorFromString(@"enableHotspotForDevice:withCompletionHandler:"),
        dev,
        wakeCB);
}

#pragma mark - list

- (void)listDevicesFor:(NSTimeInterval)seconds
            completion:(void (^)(NSArray<NSString *> *))completion {
    self.listDone = completion;
    self.seenNames = [NSMutableArray array];
    self.finished = NO;
    self.listMode = YES;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self startSession]) {
            [self finishListNow];
        }
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self finishListNow];
    });
}

- (void)finishListNow {
    @synchronized (self) {
        if (self.finished) return;
        self.finished = YES;
    }
    void (^cb)(NSArray<NSString *> *) = self.listDone;
    self.listDone = nil;
    NSArray *names = [self.seenNames copy] ?: @[];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self stopSession];
        if (cb) cb(names);
    });
}

#pragma mark - delegate (SFRemoteHotspotSessionDelegate)

- (void)session:(id)session updatedFoundDevices:(NSArray *)list {
    if (self.listMode) {
        for (id d in list) {
            NSString *n = HKDeviceName(d);
            if (n.length > 0 && ![self.seenNames containsObject:n]) {
                [self.seenNames addObject:n];
            }
        }
        return;
    }

    self.lastList = list ?: @[];
    if (self.finished) return;
    [self tryWakeFromList];
}

@end
