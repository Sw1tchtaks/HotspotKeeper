#import "HotspotBridge.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

static NSString *HBName(id dev) {
    if (!dev) return @"";
    @try {
        id v = [dev valueForKey:@"deviceName"];
        if ([v isKindOfClass:NSString.class]) return v;
    } @catch (__unused NSException *e) {}
    return @"";
}

static NSString *HBNorm(NSString *s) {
    return [s stringByReplacingOccurrencesOfString:@" " withString:@""].lowercaseString ?: @"";
}

/// Одна операция (поиск или пробуждение) = один объект с собственной сессией.
@interface HBOp : NSObject
@property (nonatomic, strong) id session;
@property (nonatomic, copy) NSString *target;           // нормализованное имя, пусто = любой
@property (nonatomic) BOOL listMode;
@property (nonatomic) BOOL waking;
@property (nonatomic) BOOL finished;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *seen;
@property (nonatomic, copy, nullable) void (^log)(NSString *);
@property (nonatomic, copy, nullable) void (^listDone)(NSArray<NSString *> *, NSString *);
@property (nonatomic, copy, nullable) void (^wakeDone)(NSString *, NSString *, NSString *);
@end

static NSMutableSet<HBOp *> *gOps;   // держим живыми до завершения

@implementation HBOp

- (void)say:(NSString *)s { if (self.log) self.log(s); }

- (BOOL)startSession {
    if (!dlopen("/System/Library/PrivateFrameworks/Sharing.framework/Sharing", RTLD_NOW)) {
        return NO;
    }
    Class cls = NSClassFromString(@"SFRemoteHotspotSession");
    if (!cls) return NO;
    @try {
        self.session = [cls new];
        [self.session setValue:self forKey:@"delegate"];
        ((void(*)(id, SEL))objc_msgSend)(self.session, NSSelectorFromString(@"startBrowsing"));
    } @catch (__unused NSException *e) {
        return NO;
    }
    return self.session != nil;
}

- (void)stopSession {
    if (!self.session) return;
    @try {
        ((void(*)(id, SEL))objc_msgSend)(self.session, NSSelectorFromString(@"stopBrowsing"));
        [self.session setValue:nil forKey:@"delegate"];
    } @catch (__unused NSException *e) {}
    self.session = nil;
}

- (void)finishList:(NSString *)err {
    if (self.finished) return;
    self.finished = YES;
    [self stopSession];
    void (^cb)(NSArray *, NSString *) = self.listDone;
    self.listDone = nil;
    if (cb) cb(self.seen.array, err);
    [gOps removeObject:self];
}

- (void)finishWake:(NSString *)ssid pw:(NSString *)pw err:(NSString *)err {
    if (self.finished) return;
    self.finished = YES;
    [self stopSession];
    void (^cb)(NSString *, NSString *, NSString *) = self.wakeDone;
    self.wakeDone = nil;
    if (cb) cb(ssid, pw, err);
    [gOps removeObject:self];
}

// SFRemoteHotspotSessionDelegate
- (void)session:(id)session updatedFoundDevices:(NSArray *)list {
    dispatch_async(dispatch_get_main_queue(), ^{ [self handle:list ?: @[]]; });
}

- (void)handle:(NSArray *)list {
    if (self.finished) return;
    for (id d in list) { NSString *n = HBName(d); if (n.length) [self.seen addObject:n]; }
    if (self.listMode || self.waking) return;

    id dev = nil;
    for (id d in list) {
        if (self.target.length == 0 || [HBNorm(HBName(d)) isEqualToString:self.target]) { dev = d; break; }
    }
    if (!dev) return;

    self.waking = YES;
    [self say:[NSString stringWithFormat:@"Нашёл «%@», бужу хотспот…", HBName(dev)]];
    void (^cb)(id, id, id, id) = ^(id a, id b, id c, id d2) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *ssid = [a isKindOfClass:NSString.class] ? a : nil;
            NSString *pw   = [b isKindOfClass:NSString.class] ? b : nil;
            if (ssid.length) { [self finishWake:ssid pw:pw err:nil]; return; }
            NSError *e = [d2 isKindOfClass:NSError.class] ? d2 : ([c isKindOfClass:NSError.class] ? c : nil);
            [self finishWake:nil pw:nil err:e.localizedDescription ?: @"телефон не отозвался"];
        });
    };
    @try {
        ((void(*)(id, SEL, id, id))objc_msgSend)(
            self.session, NSSelectorFromString(@"enableHotspotForDevice:withCompletionHandler:"), dev, cb);
    } @catch (NSException *e) {
        [self finishWake:nil pw:nil err:e.reason ?: @"исключение"];
    }
}

@end

@implementation HotspotBridge

+ (HBOp *)newOp {
    if (!gOps) gOps = [NSMutableSet set];
    HBOp *op = [HBOp new];
    op.seen = [NSMutableOrderedSet orderedSet];
    [gOps addObject:op];
    return op;
}

+ (void)listDevicesFor:(NSTimeInterval)seconds
            completion:(void (^)(NSArray<NSString *> *, NSString *))completion {
    HBOp *op = [self newOp];
    op.listMode = YES;
    op.listDone = completion;
    if (![op startSession]) { [op finishList:@"Приватный API Sharing недоступен"]; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [op finishList:nil]; });
}

+ (void)wakeTarget:(NSString *)target
           timeout:(NSTimeInterval)timeout
               log:(void (^)(NSString *))log
        completion:(void (^)(NSString *, NSString *, NSString *))completion {
    HBOp *op = [self newOp];
    op.target = HBNorm(target ?: @"");
    op.log = log;
    op.wakeDone = completion;
    if (![op startSession]) { [op finishWake:nil pw:nil err:@"Приватный API Sharing недоступен"]; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (op.waking) {
            [op finishWake:nil pw:nil err:@"телефон не ответил на пробуждение"];
        } else if (op.seen.count) {
            [op finishWake:nil pw:nil err:[NSString stringWithFormat:@"«%@» не найден, рядом: %@",
                                           target, [op.seen.array componentsJoinedByString:@", "]]];
        } else {
            [op finishWake:nil pw:nil err:@"телефон не найден по Bluetooth"];
        }
    });
}

@end
