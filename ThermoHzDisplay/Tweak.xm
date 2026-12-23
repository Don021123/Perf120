#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <substrate.h>
#import <roothide.h>

static NSString *const kPrefsVirtualPath = @"/var/mobile/Library/Preferences/com.custom.thermohz.plist";
static CFStringRef const kNotifyApplyDisplay = CFSTR("com.custom.thermohz.applyDisplay");

static os_unfair_lock gHzLock = OS_UNFAIR_LOCK_INIT;
static BOOL gHzActive = NO;
static float gTargetHz = 120.0f;
static float gMinBoostHz = 80.0f;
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

    // 不干预管理 App 自身，确保首页能读取到系统真实温控与状态
    if ([bundleID isEqualToString:@"com.custom.thermohz.app"]) {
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

    NSInteger scope = cfg[@"hzScope"] ? [cfg[@"hzScope"] integerValue] : 1; // 0 = 仅白名单 + SpringBoard/backboardd, 1 = 全局
    BOOL activeForThisProcess = NO;

    if (isSystemDisplayDaemon(procName)) {
        if ([procName isEqualToString:@"replayd"]) {
            activeForThisProcess = cfg[@"hzUnlockReplay"] ? [cfg[@"hzUnlockReplay"] boolValue] : YES;
        } else {
            activeForThisProcess = YES;
        }
    } else if (bundleID.length > 0) {
        if (scope == 1) {
            // 全局模式：默认对所有非黑名单 App 生效（跳过关键后台系统进程）
            activeForThisProcess = YES;
        } else {
            NSDictionary *apps = [cfg[@"hzApps"] isKindOfClass:[NSDictionary class]] ? cfg[@"hzApps"] : nil;
            activeForThisProcess = [apps[bundleID] boolValue];
        }
    }

    float target = cfg[@"hzTarget"] ? [cfg[@"hzTarget"] floatValue] : 120.0f;
    if (target < 60.0f || target > 120.0f) target = 120.0f;

    BOOL lockMin = [cfg[@"hzLockMin80"] boolValue];
    BOOL bypassLPM = cfg[@"hzBypassLPM"] ? [cfg[@"hzBypassLPM"] boolValue] : YES;
    BOOL bypassThermal = cfg[@"hzBypassThermal"] ? [cfg[@"hzBypassThermal"] boolValue] : YES;
    BOOL unlockReplay = cfg[@"hzUnlockReplay"] ? [cfg[@"hzUnlockReplay"] boolValue] : YES;

    os_unfair_lock_lock(&gHzLock);
    gHzActive = activeForThisProcess;
    gTargetHz = target;
    gMinBoostHz = (target >= 90.0f) ? 80.0f : 60.0f;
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

static inline CAFrameRateRange adjustFrameRateRange(CAFrameRateRange range) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    float target = gTargetHz;
    float minBoost = gMinBoostHz;
    BOOL lockMin = gLockMin80;
    os_unfair_lock_unlock(&gHzLock);

    if (!active) return range;

    // 保留低帧率视频/静态节能动画（如 24fps / 30fps），仅对 >= 55Hz（60Hz / 80Hz 滚动与交互）解除上限
    float maxVal = range.maximum;
    float prefVal = range.preferred;
    if (maxVal >= 55.0f || prefVal >= 55.0f || (maxVal == 0.0f && prefVal == 0.0f)) {
        CAFrameRateRange out = range;
        if (target >= 60.0f) {
            out.maximum = target;
            out.preferred = target;
            if (lockMin) {
                out.minimum = (minBoost <= target) ? minBoost : target;
            } else if (out.minimum > target) {
                out.minimum = target;
            }
        }
        return out;
    }
    return range;
}

// ================= Hook: CADisplayLink & CAAnimation =================

static void (*orig_CADisplayLink_setRange)(id, SEL, CAFrameRateRange);
static void hook_CADisplayLink_setRange(id self, SEL _cmd, CAFrameRateRange range) {
    orig_CADisplayLink_setRange(self, _cmd, adjustFrameRateRange(range));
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
    orig_CAAnimation_setRange(self, _cmd, adjustFrameRateRange(range));
}

// ================= Hook: CADisplay / CAWindowServerDisplay (Accessibility 60Hz limit) =================

static BOOL (*orig_accessibilityFrameRateLimitEnabled)(id, SEL);
static BOOL hook_accessibilityFrameRateLimitEnabled(id self, SEL _cmd) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    float target = gTargetHz;
    os_unfair_lock_unlock(&gHzLock);

    if (active && target > 60.0f) {
        return NO;
    }
    return orig_accessibilityFrameRateLimitEnabled ? orig_accessibilityFrameRateLimitEnabled(self, _cmd) : NO;
}

// ================= Hook: NSProcessInfo (LPM 保持高刷 + 屏蔽应用层发热降帧) =================

static BOOL (*orig_isLowPowerModeEnabled)(id, SEL);
static BOOL hook_isLowPowerModeEnabled(id self, SEL _cmd) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    BOOL bypassLPM = gBypassLPM;
    os_unfair_lock_unlock(&gHzLock);

    if (active && bypassLPM) {
        return NO;
    }
    return orig_isLowPowerModeEnabled(self, _cmd);
}

static NSProcessInfoThermalState (*orig_thermalState)(id, SEL);
static NSProcessInfoThermalState hook_thermalState(id self, SEL _cmd) {
    os_unfair_lock_lock(&gHzLock);
    BOOL active = gHzActive;
    BOOL bypassThermal = gBypassThermalState;
    os_unfair_lock_unlock(&gHzLock);

    if (active && bypassThermal) {
        return NSProcessInfoThermalStateNominal;
    }
    return orig_thermalState(self, _cmd);
}

// ================= Hook: replayd (录屏防降帧) =================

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

        // 绝不注入自身管理 App 或核心温控守护进程
        if ([bundleID isEqualToString:@"com.custom.thermohz.app"] ||
            [procName isEqualToString:@"thermalmonitord"]) {
            return;
        }

        reloadDisplayConfig();

        BOOL isDaemon = isSystemDisplayDaemon(procName);
        os_unfair_lock_lock(&gHzLock);
        BOOL activeNow = gHzActive;
        os_unfair_lock_unlock(&gHzLock);

        // 非守护进程若未命中白名单/全局开关，直接零开销退出，不挂任何 Hook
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
                             (IMP)hook_accessibilityFrameRateLimitEnabled, (IMP *)&orig_accessibilityFrameRateLimitEnabled);

            Class caDisplayCls = NSClassFromString(@"CADisplay");
            safeHookInstance(caDisplayCls, @"accessibilityFrameRateLimitEnabled",
                             (IMP)hook_accessibilityFrameRateLimitEnabled, (IMP *)&orig_accessibilityFrameRateLimitEnabled);

            // backboardd / SpringBoard 不篡改全局 LPM 状态，仅对应用层与动画层生效，防止系统电量图标/状态错乱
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
