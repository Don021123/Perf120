#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <math.h>
#import <substrate.h>
#import <roothide.h>

static NSString *const kPrefsVirtualPath = @"/var/mobile/Library/Preferences/com.custom.thermohz.plist";
static CFStringRef const kNotifyApplyDisplay = CFSTR("com.custom.thermohz.applyDisplay");

static os_unfair_lock gHzLock = OS_UNFAIR_LOCK_INIT;
static BOOL gHzActive = NO;
static float gTargetHz = 120.0f;
static BOOL gLockMin80 = NO;
static BOOL gBypassLPM = YES;
static BOOL gBypassThermalState = YES;
static BOOL gUnlockReplay = YES;

static BOOL isSystemDisplayDaemon(NSString *procName) {
    return [procName isEqualToString:@"SpringBoard"] ||
           [procName isEqualToString:@"backboardd"] ||
           [procName isEqualToString:@"replayd"];
}

static void reloadDisplayConfig(void) {
    NSString *procName = [NSProcessInfo processInfo].processName ?: @"";
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier ?: @"";

    // 不干预系统「设置」，保证设置面板自身绝对稳定且能读取真实温控状态
    if ([bundleID isEqualToString:@"com.apple.Preferences"]) {
        os_unfair_lock_lock(&gHzLock);
        gHzActive = NO;
        os_unfair_lock_unlock(&gHzLock);
        return;
    }

    NSString *path = jbroot(kPrefsVirtualPath);
    NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![cfg isKindOfClass:[NSDictionary class]] || ![cfg[@"hzEnabled"] boolValue]) {
        os_unfair_lock_lock(&gHzLock);
        gHzActive = NO;
        os_unfair_lock_unlock(&gHzLock);
        return;
    }

    NSInteger scope = cfg[@"hzScope"] ? [cfg[@"hzScope"] integerValue] : 1; // 0 = 仅白名单 + 系统界面, 1 = 全局
    BOOL activeForThisProcess = NO;

    if (isSystemDisplayDaemon(procName)) {
        if ([procName isEqualToString:@"replayd"]) {
            activeForThisProcess = cfg[@"hzUnlockReplay"] ? [cfg[@"hzUnlockReplay"] boolValue] : YES;
        } else {
            activeForThisProcess = YES;
        }
    } else if (bundleID.length > 0) {
        if (scope == 1) {
            activeForThisProcess = YES;
        } else {
            NSDictionary *apps = [cfg[@"hzApps"] isKindOfClass:[NSDictionary class]] ? cfg[@"hzApps"] : nil;
            activeForThisProcess = [apps[bundleID] boolValue];
        }
    }

    float target = cfg[@"hzTarget"] ? [cfg[@"hzTarget"] floatValue] : 120.0f;
    if (!isfinite(target) || target < 60.0f || target > 120.0f) {
        target = 120.0f;
    }

    BOOL lockMin = [cfg[@"hzLockMin80"] boolValue];
    BOOL bypassLPM = cfg[@"hzBypassLPM"] ? [cfg[@"hzBypassLPM"] boolValue] : YES;
    BOOL bypassThermal = cfg[@"hzBypassThermal"] ? [cfg[@"hzBypassThermal"] boolValue] : YES;
    BOOL unlockReplay = cfg[@"hzUnlockReplay"] ? [cfg[@"hzUnlockReplay"] boolValue] : YES;

    os_unfair_lock_lock(&gHzLock);
    gHzActive = activeForThisProcess;
    gTargetHz = target;
    gLockMin80 = lockMin;
    gBypassLPM = bypassLPM;
    gBypassThermalState = bypassThermal;
    gUnlockReplay = unlockReplay;
    os_unfair_lock_unlock(&gHzLock);
}

static void onDisplayConfigChanged(CFNotificationCenterRef center,
                                   void *observer,
                                   CFStringRef name,
                                   const void *object,
                                   CFDictionaryRef userInfo) {
    @autoreleasepool {
        reloadDisplayConfig();
    }
}

// 严格遵守 QuartzCore CAFrameRateRange 校验不变量：
// 1. 若非 {0,0,0}，minimum 必须 > 0；
// 2. 必须满足 0 < minimum <= preferred <= maximum <= 120。
static inline CAFrameRateRange adjustFrameRateRange(CAFrameRateRange range) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    float target = gTargetHz;
    BOOL lockMin = gLockMin80;
    os_unfair_lock_unlock(&gHzLock);

    if (!active) return range;

    // 保留低帧率视频/静态节能动画（如 24fps/30fps）；仅对高刷新率请求（>= 55Hz）和默认档位（{0,0,0}）进行解锁
    BOOL isDefaultRange = (range.minimum == 0.0f && range.maximum == 0.0f && range.preferred == 0.0f);
    BOOL isHighRateRequest = (range.maximum >= 55.0f || range.preferred >= 55.0f);
    if (!isDefaultRange && !isHighRateRequest) {
        return range;
    }

    float maxF = (target >= 60.0f && target <= 120.0f) ? target : 120.0f;
    float minF = 0.0f;

    if (lockMin) {
        minF = (maxF >= 80.0f) ? 80.0f : 60.0f;
    } else if (range.minimum >= 1.0f && isfinite(range.minimum)) {
        minF = (range.minimum <= maxF) ? range.minimum : maxF;
    } else {
        // 关键修复：绝对不能将 minimum 留为 0，否则 QuartzCore 必抛 NSInvalidArgumentException 进安全模式
        minF = 10.0f;
    }

    if (minF < 1.0f) minF = 10.0f;
    if (minF > maxF) minF = maxF;

    CAFrameRateRange out = CAFrameRateRangeMake(minF, maxF, maxF);
    return out;
}

// ================= Hook: CADisplayLink & CAAnimation =================

static void (*orig_CADisplayLink_setRange)(id, SEL, CAFrameRateRange);
static void hook_CADisplayLink_setRange(id self, SEL _cmd, CAFrameRateRange range) {
    CAFrameRateRange adjusted = adjustFrameRateRange(range);
    @try {
        orig_CADisplayLink_setRange(self, _cmd, adjusted);
    } @catch (NSException *e) {
        orig_CADisplayLink_setRange(self, _cmd, range);
    }
}

static void (*orig_CADisplayLink_setFPS)(id, SEL, NSInteger);
static void hook_CADisplayLink_setFPS(id self, SEL _cmd, NSInteger fps) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    NSInteger target = (NSInteger)gTargetHz;
    os_unfair_lock_unlock(&gHzLock);

    if (active && (fps == 0 || fps >= 55)) {
        fps = target;
    }
    orig_CADisplayLink_setFPS(self, _cmd, fps);
}

static void (*orig_CAAnimation_setRange)(id, SEL, CAFrameRateRange);
static void hook_CAAnimation_setRange(id self, SEL _cmd, CAFrameRateRange range) {
    CAFrameRateRange adjusted = adjustFrameRateRange(range);
    @try {
        orig_CAAnimation_setRange(self, _cmd, adjusted);
    } @catch (NSException *e) {
        orig_CAAnimation_setRange(self, _cmd, range);
    }
}

// ================= Hook: CAWindowServerDisplay & CADisplay（独立原始指针，绝不共享） =================

static BOOL (*orig_wsDisplay_a11yLimit)(id, SEL);
static BOOL hook_wsDisplay_a11yLimit(id self, SEL _cmd) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    float target = gTargetHz;
    os_unfair_lock_unlock(&gHzLock);

    if (active && target > 60.0f) return NO;
    return orig_wsDisplay_a11yLimit ? orig_wsDisplay_a11yLimit(self, _cmd) : NO;
}

static BOOL (*orig_caDisplay_a11yLimit)(id, SEL);
static BOOL hook_caDisplay_a11yLimit(id self, SEL _cmd) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    float target = gTargetHz;
    os_unfair_lock_unlock(&gHzLock);

    if (active && target > 60.0f) return NO;
    return orig_caDisplay_a11yLimit ? orig_caDisplay_a11yLimit(self, _cmd) : NO;
}

// ================= Hook: NSProcessInfo (仅非系统桌面进程生效) =================

static BOOL (*orig_isLowPowerModeEnabled)(id, SEL);
static BOOL hook_isLowPowerModeEnabled(id self, SEL _cmd) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    BOOL bypassLPM = gBypassLPM;
    os_unfair_lock_unlock(&gHzLock);

    if (active && bypassLPM) return NO;
    return orig_isLowPowerModeEnabled(self, _cmd);
}

static NSProcessInfoThermalState (*orig_thermalState)(id, SEL);
static NSProcessInfoThermalState hook_thermalState(id self, SEL _cmd) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    BOOL bypassThermal = gBypassThermalState;
    os_unfair_lock_unlock(&gHzLock);

    if (active && bypassThermal) return NSProcessInfoThermalStateNominal;
    return orig_thermalState(self, _cmd);
}

// ================= Hook: replayd =================

static id (*orig_AVWriter_init)(id, SEL, NSString *, NSDictionary *);
static id hook_AVWriter_init(id self, SEL _cmd, NSString *mediaType, NSDictionary *outputSettings) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    BOOL unlockReplay = gUnlockReplay;
    float target = gTargetHz;
    os_unfair_lock_unlock(&gHzLock);

    if (active && unlockReplay && [outputSettings isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *mut = [outputSettings mutableCopy];
        id compProps = mut[@"AVVideoCompressionPropertiesKey"];
        if ([compProps isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *mutComp = [compProps mutableCopy];
            if (mutComp[@"ExpectedFrameRate"]) {
                mutComp[@"ExpectedFrameRate"] = @(target);
            }
            mut[@"AVVideoCompressionPropertiesKey"] = mutComp;
        }
        return orig_AVWriter_init(self, _cmd, mediaType, mut);
    }
    return orig_AVWriter_init(self, _cmd, mediaType, outputSettings);
}

static void safeHookInstance(Class cls, NSString *selName, IMP replacement, IMP *origOut) {
    if (!cls) return;
    SEL sel = NSSelectorFromString(selName);
    if (class_getInstanceMethod(cls, sel)) {
        MSHookMessageEx(cls, sel, replacement, origOut);
    }
}

%ctor {
    @autoreleasepool {
        NSString *procName = [NSProcessInfo processInfo].processName ?: @"";
        NSString *bundleID = [NSBundle mainBundle].bundleIdentifier ?: @"";

        if ([bundleID isEqualToString:@"com.apple.Preferences"] ||
            [procName isEqualToString:@"thermalmonitord"]) {
            return;
        }

        reloadDisplayConfig();

        BOOL isDaemon = isSystemDisplayDaemon(procName);
        os_unfair_lock_lock(&gHzLock);
        BOOL activeNow = gHzActive;
        os_unfair_lock_unlock(&gHzLock);

        if (!isDaemon && !activeNow) {
            return;
        }

        if ([procName isEqualToString:@"replayd"]) {
            Class writerCls = NSClassFromString(@"AVAssetWriterInput");
            safeHookInstance(writerCls, @"initWithMediaType:outputSettings:",
                             (IMP)hook_AVWriter_init, (IMP *)&orig_AVWriter_init);
            safeHookInstance([NSProcessInfo class], @"thermalState",
                             (IMP)hook_thermalState, (IMP *)&orig_thermalState);
        } else {
            if (@available(iOS 15.0, *)) {
                safeHookInstance([CADisplayLink class], @"setPreferredFrameRateRange:",
                                 (IMP)hook_CADisplayLink_setRange, (IMP *)&orig_CADisplayLink_setRange);
                safeHookInstance([CAAnimation class], @"setPreferredFrameRateRange:",
                                 (IMP)hook_CAAnimation_setRange, (IMP *)&orig_CAAnimation_setRange);
            }
            safeHookInstance([CADisplayLink class], @"setPreferredFramesPerSecond:",
                             (IMP)hook_CADisplayLink_setFPS, (IMP *)&orig_CADisplayLink_setFPS);

            Class wsDisplayCls = NSClassFromString(@"CAWindowServerDisplay");
            safeHookInstance(wsDisplayCls, @"accessibilityFrameRateLimitEnabled",
                             (IMP)hook_wsDisplay_a11yLimit, (IMP *)&orig_wsDisplay_a11yLimit);

            Class caDisplayCls = NSClassFromString(@"CADisplay");
            safeHookInstance(caDisplayCls, @"accessibilityFrameRateLimitEnabled",
                             (IMP)hook_caDisplay_a11yLimit, (IMP *)&orig_caDisplay_a11yLimit);

            if (![procName isEqualToString:@"backboardd"] && ![procName isEqualToString:@"SpringBoard"]) {
                safeHookInstance([NSProcessInfo class], @"isLowPowerModeEnabled",
                                 (IMP)hook_isLowPowerModeEnabled, (IMP *)&orig_isLowPowerModeEnabled);
                safeHookInstance([NSProcessInfo class], @"thermalState",
                                 (IMP)hook_thermalState, (IMP *)&orig_thermalState);
            }
        }

        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL,
                                        onDisplayConfigChanged,
                                        kNotifyApplyDisplay,
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}
