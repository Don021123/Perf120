#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <substrate.h>
#import <roothide.h>

static NSString *const kPrefsVirtualPath = @"/var/mobile/Library/Preferences/com.custom.thermohz.plist";
static CFStringRef const kNotifyApplyThermal = CFSTR("com.custom.thermohz.applyThermal");

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static BOOL gThermalEnabled = NO;
static BOOL gThermalBypass = YES;
static BOOL gAntiDimming = YES;
static NSString *gThermalMode = @"nominal"; // "default" | "nominal" | "light" | "moderate" | "heavy"
static __strong id gCommonProduct = nil;

static void reloadThermalConfig(void) {
    NSString *path = jbroot(kPrefsVirtualPath);
    NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![cfg isKindOfClass:[NSDictionary class]]) {
        os_unfair_lock_lock(&gLock);
        gThermalEnabled = NO;
        gThermalBypass = YES;
        gAntiDimming = YES;
        gThermalMode = @"nominal";
        os_unfair_lock_unlock(&gLock);
        return;
    }

    BOOL enabled = [cfg[@"thermalEnabled"] boolValue];
    BOOL bypass = cfg[@"thermalBypass"] ? [cfg[@"thermalBypass"] boolValue] : YES;
    BOOL antiDim = cfg[@"antiDimming"] ? [cfg[@"antiDimming"] boolValue] : YES;
    NSString *mode = [cfg[@"thermalMode"] isKindOfClass:[NSString class]] ? cfg[@"thermalMode"] : @"nominal";
    if (![@[@"default", @"nominal", @"light", @"moderate", @"heavy"] containsObject:mode]) {
        mode = @"nominal";
    }

    os_unfair_lock_lock(&gLock);
    gThermalEnabled = enabled;
    gThermalBypass = bypass;
    gAntiDimming = antiDim;
    gThermalMode = [mode copy];
    os_unfair_lock_unlock(&gLock);
}

static void applyThermalSimulationModeNow(void) {
    os_unfair_lock_lock(&gLock);
    BOOL enabled = gThermalEnabled;
    NSString *mode = [gThermalMode copy];
    id product = gCommonProduct;
    os_unfair_lock_unlock(&gLock);

    if (!product) return;
    SEL simSel = NSSelectorFromString(@"putDeviceInThermalSimulationMode:");
    if (![product respondsToSelector:simSel]) return;

    NSString *targetMode = nil;
    if (!enabled || [mode isEqualToString:@"default"]) {
        targetMode = @"nominal";
    } else {
        targetMode = mode;
    }

    @try {
        ((void (*)(id, SEL, NSString *))objc_msgSend)(product, simSel, targetMode);
    } @catch (NSException *e) {
    }
}

static void onThermalConfigChanged(CFNotificationCenterRef center,
                                   void *observer,
                                   CFStringRef name,
                                   const void *object,
                                   CFDictionaryRef userInfo) {
    @autoreleasepool {
        reloadThermalConfig();
        applyThermalSimulationModeNow();
    }
}

// 递归将 backlightComponentControl 中的亮度/功率上限数组统一锁定为第一档（最高值），防止发热暗屏
static id patchBacklightObject(id obj, BOOL insideBacklight) {
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        NSMutableDictionary *mut = [NSMutableDictionary dictionaryWithCapacity:dict.count];
        for (id key in dict) {
            id val = dict[key];
            BOOL isBL = insideBacklight;
            if ([key isKindOfClass:[NSString class]]) {
                NSString *k = (NSString *)key;
                if ([k rangeOfString:@"backlight" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                    isBL = YES;
                }
            }
            mut[key] = patchBacklightObject(val, isBL);
        }
        return mut;
    }
    if (insideBacklight && [obj isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)obj;
        if (arr.count > 1 && [arr.firstObject isKindOfClass:[NSNumber class]]) {
            id first = arr.firstObject;
            NSMutableArray *filled = [NSMutableArray arrayWithCapacity:arr.count];
            for (NSUInteger i = 0; i < arr.count; i++) {
                [filled addObject:first];
            }
            return filled;
        }
        NSMutableArray *mutArr = [NSMutableArray arrayWithCapacity:arr.count];
        for (id item in arr) {
            [mutArr addObject:patchBacklightObject(item, insideBacklight)];
        }
        return mutArr;
    }
    return obj;
}

// ================= Hook: NSDictionary (ThermalMonitor 背光表补丁) =================

static id (*orig_dictWithContentsOfFile)(id, SEL, NSString *);
static id hook_dictWithContentsOfFile(id self, SEL _cmd, NSString *path) {
    id res = orig_dictWithContentsOfFile(self, _cmd, path);
    if (!res || ![path isKindOfClass:[NSString class]]) return res;

    os_unfair_lock_lock(&gLock);
    BOOL enabled = gThermalEnabled;
    BOOL antiDim = gAntiDimming;
    os_unfair_lock_unlock(&gLock);

    if (enabled && antiDim &&
        [path hasPrefix:@"/System/Library/ThermalMonitor/"] &&
        [path hasSuffix:@".plist"]) {
        @try {
            return patchBacklightObject(res, NO);
        } @catch (NSException *e) {
            return res;
        }
    }
    return res;
}

// ================= Hook: CommonProduct =================

static id (*orig_initProduct)(id, SEL, id);
static id hook_initProduct(id self, SEL _cmd, id arg) {
    id inst = orig_initProduct(self, _cmd, arg);
    if (inst) {
        os_unfair_lock_lock(&gLock);
        gCommonProduct = inst;
        os_unfair_lock_unlock(&gLock);

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            reloadThermalConfig();
            os_unfair_lock_lock(&gLock);
            BOOL enabled = gThermalEnabled;
            NSString *mode = [gThermalMode copy];
            os_unfair_lock_unlock(&gLock);
            if (enabled && ![mode isEqualToString:@"default"]) {
                applyThermalSimulationModeNow();
            }
        });
    }
    return inst;
}

static void (*orig_tryTakeAction)(id, SEL);
static void hook_tryTakeAction(id self, SEL _cmd) {
    os_unfair_lock_lock(&gLock);
    BOOL enabled = gThermalEnabled;
    BOOL bypass = gThermalBypass;
    NSString *mode = gThermalMode;
    os_unfair_lock_unlock(&gLock);

    // 仅在“解除温控 + 满血常温”下屏蔽主动降频；切到 light/moderate/heavy 时放行以便模拟降频策略生效
    if (enabled && bypass && [mode isEqualToString:@"nominal"]) {
        return;
    }
    if (orig_tryTakeAction) orig_tryTakeAction(self, _cmd);
}

static void (*orig_simulateLightThermalPressure)(id, SEL);
static void hook_simulateLightThermalPressure(id self, SEL _cmd) {
    os_unfair_lock_lock(&gLock);
    BOOL enabled = gThermalEnabled;
    BOOL bypass = gThermalBypass;
    NSString *mode = gThermalMode;
    os_unfair_lock_unlock(&gLock);

    if (enabled && bypass && [mode isEqualToString:@"nominal"]) {
        return;
    }
    if (orig_simulateLightThermalPressure) orig_simulateLightThermalPressure(self, _cmd);
}

static void (*orig_updatePowerzoneTelemetry)(id, SEL);
static void hook_updatePowerzoneTelemetry(id self, SEL _cmd) {
    os_unfair_lock_lock(&gLock);
    BOOL enabled = gThermalEnabled;
    BOOL bypass = gThermalBypass;
    NSString *mode = gThermalMode;
    os_unfair_lock_unlock(&gLock);

    if (enabled && bypass && [mode isEqualToString:@"nominal"]) {
        return;
    }
    if (orig_updatePowerzoneTelemetry) orig_updatePowerzoneTelemetry(self, _cmd);
}

// ================= Hook: HidSensors (屏蔽真实温度事件覆盖自定义档位) =================

static void (*orig_handleTemperatureEvent)(id, SEL, id);
static void hook_handleTemperatureEvent(id self, SEL _cmd, id event) {
    os_unfair_lock_lock(&gLock);
    BOOL enabled = gThermalEnabled;
    BOOL bypass = gThermalBypass;
    NSString *mode = gThermalMode;
    os_unfair_lock_unlock(&gLock);

    if (enabled && bypass && ![mode isEqualToString:@"default"]) {
        return;
    }
    if (orig_handleTemperatureEvent) orig_handleTemperatureEvent(self, _cmd, event);
}

static void safeHookInstance(Class cls, NSString *selName, IMP replacement, IMP *origOut) {
    if (!cls) return;
    SEL sel = NSSelectorFromString(selName);
    if (class_getInstanceMethod(cls, sel)) {
        MSHookMessageEx(cls, sel, replacement, origOut);
    }
}

static void safeHookClass(Class cls, NSString *selName, IMP replacement, IMP *origOut) {
    if (!cls) return;
    Class meta = object_getClass((id)cls);
    SEL sel = NSSelectorFromString(selName);
    if (meta && class_getInstanceMethod(meta, sel)) {
        MSHookMessageEx(meta, sel, replacement, origOut);
    }
}

%ctor {
    @autoreleasepool {
        NSString *proc = [NSProcessInfo processInfo].processName;
        if (![proc isEqualToString:@"thermalmonitord"]) return;

        reloadThermalConfig();

        safeHookClass([NSDictionary class], @"dictionaryWithContentsOfFile:",
                      (IMP)hook_dictWithContentsOfFile, (IMP *)&orig_dictWithContentsOfFile);

        Class commonProductCls = NSClassFromString(@"CommonProduct");
        safeHookInstance(commonProductCls, @"initProduct:",
                         (IMP)hook_initProduct, (IMP *)&orig_initProduct);
        safeHookInstance(commonProductCls, @"tryTakeAction",
                         (IMP)hook_tryTakeAction, (IMP *)&orig_tryTakeAction);
        safeHookInstance(commonProductCls, @"simulateLightThermalPressure",
                         (IMP)hook_simulateLightThermalPressure, (IMP *)&orig_simulateLightThermalPressure);
        safeHookInstance(commonProductCls, @"updatePowerzoneTelemetry",
                         (IMP)hook_updatePowerzoneTelemetry, (IMP *)&orig_updatePowerzoneTelemetry);

        Class hidSensorsCls = NSClassFromString(@"HidSensors");
        safeHookInstance(hidSensorsCls, @"handleTemperatureEvent:",
                         (IMP)hook_handleTemperatureEvent, (IMP *)&orig_handleTemperatureEvent);

        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL,
                                        onThermalConfigChanged,
                                        kNotifyApplyThermal,
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}
