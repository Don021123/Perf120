#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <substrate.h>
#import <roothide.h>
#import <notify.h>
#import <objc/runtime.h>
#import <string.h>
#import <math.h>
#import "SharedConfig.h"

#ifdef __cplusplus
extern "C" {
#endif
extern char ***_NSGetArgv(void);
#ifdef __cplusplus
}
#endif

@interface CommonProduct : NSObject
- (void)putDeviceInThermalSimulationMode:(NSString *)simulationMode;
@end

static int gCPUToken = NOTIFY_TOKEN_INVALID;
static int gHZToken  = NOTIFY_TOKEN_INVALID;

static P120CPUConfig gCPU = { NO, P120ThermalOff };
static P120HZConfig  gHZ  = { YES, 80, 120, YES, YES, YES, 120 };

static __weak CommonProduct *gCurrentProduct = nil;
static BOOL gApplyingThermal = NO;
static BOOL gAllowPowerSpoof = NO;

#pragma mark - State Sync Helpers

static void P120RefreshCPUFromNotify(void) {
    if (gCPUToken == NOTIFY_TOKEN_INVALID) return;
    uint64_t state = 0;
    if (notify_get_state(gCPUToken, &state) == NOTIFY_STATUS_OK) {
        gCPU = P120UnpackCPU(state);
    }
}

static void P120RefreshHZFromNotify(void) {
    if (gHZToken == NOTIFY_TOKEN_INVALID) return;
    uint64_t state = 0;
    if (notify_get_state(gHZToken, &state) == NOTIFY_STATUS_OK && state != 0) {
        gHZ = P120UnpackHZ(state);
    }
}

static void P120PublishPrefsFromDisk(void) {
    NSString *prefsPath = jbroot(kP120PrefsRelPath);
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:prefsPath];
    P120ParseDict(dict, &gCPU, &gHZ);

    if (gCPUToken != NOTIFY_TOKEN_INVALID) {
        notify_set_state(gCPUToken, P120PackCPU(gCPU));
        notify_post(kP120NotifyCPU);
    }
    if (gHZToken != NOTIFY_TOKEN_INVALID) {
        notify_set_state(gHZToken, P120PackHZ(gHZ));
        notify_post(kP120NotifyHZ);
    }
}

static void P120ApplyThermalMode(void) {
    P120RefreshCPUFromNotify();
    CommonProduct *product = gCurrentProduct;
    if (!product || ![product respondsToSelector:@selector(putDeviceInThermalSimulationMode:)]) {
        return;
    }
    NSString *modeStr = gCPU.cpuEnabled ? P120ThermalString(gCPU.thermalMode) : @"off";
    gApplyingThermal = YES;
    [product putDeviceInThermalSimulationMode:modeStr];
    gApplyingThermal = NO;
}

#pragma mark - Group 1: thermalmonitord (CPU & Thermal Control)

%group thermalmonitord

%hook CommonProduct

- (id)initProduct:(id)data {
    id obj = %orig;
    if (obj && [obj respondsToSelector:@selector(putDeviceInThermalSimulationMode:)]) {
        gCurrentProduct = obj;
        P120ApplyThermalMode();
        notify_post(kP120NotifySyncReq);
    }
    return obj;
}

- (void)putDeviceInThermalSimulationMode:(NSString *)simulationMode {
    if (!gApplyingThermal && gCPU.cpuEnabled && gCPU.thermalMode != P120ThermalOff) {
        NSString *target = P120ThermalString(gCPU.thermalMode);
        if (![simulationMode isEqualToString:target]) {
            %orig(target);
            return;
        }
    }
    %orig;
}

%end

%end

#pragma mark - Group 2: 120Hz Unlock (Apps / SpringBoard / backboardd)

static inline CAFrameRateRange P120UpgradeRange(CAFrameRateRange range) {
    if (!gHZ.hzEnabled) return range;
    if (!isfinite(range.minimum) || !isfinite(range.maximum) || !isfinite(range.preferred)) {
        return range;
    }
    // 保留低帧率定时器（例如 1~30Hz 熄屏/视频），升级默认或 60Hz+ 刷新率
    if (range.maximum == 0.0f || range.maximum >= 55.0f) {
        float minVal = (float)gHZ.minFPS;
        float maxVal = (float)gHZ.maxFPS;
        if (minVal < 10.0f) minVal = 10.0f;
        if (maxVal < 60.0f) maxVal = 60.0f;
        if (maxVal > 120.0f) maxVal = 120.0f;
        if (minVal > maxVal) minVal = maxVal;

        float outMax  = (range.maximum > maxVal && range.maximum <= 120.0f) ? range.maximum : maxVal;
        float outMin  = MIN(MAX(range.minimum, minVal), outMax);
        float outPref = MIN(MAX(outMax, outMin), outMax);
        return CAFrameRateRangeMake(outMin, outMax, outPref);
    }
    return range;
}

%group FrameRateUnlock

%hook CADisplayLink

- (void)setPreferredFrameRateRange:(CAFrameRateRange)preferredFrameRateRange {
    @try {
        %orig(P120UpgradeRange(preferredFrameRateRange));
    } @catch (NSException *e) {
        %orig(preferredFrameRateRange);
    }
}

- (void)setPreferredFramesPerSecond:(NSInteger)preferredFramesPerSecond {
    if (gHZ.hzEnabled && (preferredFramesPerSecond == 0 || preferredFramesPerSecond >= 55)) {
        %orig((NSInteger)gHZ.maxFPS);
        return;
    }
    %orig;
}

%end

%hook CAAnimation

- (void)setPreferredFrameRateRange:(CAFrameRateRange)preferredFrameRateRange {
    @try {
        %orig(P120UpgradeRange(preferredFrameRateRange));
    } @catch (NSException *e) {
        %orig(preferredFrameRateRange);
    }
}

%end

%hook NSProcessInfo

- (BOOL)isLowPowerModeEnabled {
    if (gAllowPowerSpoof && gHZ.hzEnabled && gHZ.bypassLowPower) {
        return NO;
    }
    return %orig;
}

- (NSProcessInfoThermalState)thermalState {
    if (gAllowPowerSpoof && gHZ.hzEnabled && gHZ.bypassThermal) {
        return NSProcessInfoThermalStateNominal;
    }
    return %orig;
}

%end

%end

#pragma mark - Group 3: backboardd Accessibility Limit Bypass

static BOOL (*orig_CAWSD_axLimit)(id self, SEL _cmd);
static BOOL hook_CAWSD_axLimit(id self, SEL _cmd) {
    return gHZ.hzEnabled ? NO : orig_CAWSD_axLimit(self, _cmd);
}

static BOOL (*orig_CADisplay_axLimit)(id self, SEL _cmd);
static BOOL hook_CADisplay_axLimit(id self, SEL _cmd) {
    return gHZ.hzEnabled ? NO : orig_CADisplay_axLimit(self, _cmd);
}

static BOOL (*orig_AXSettings_axLimit)(id self, SEL _cmd);
static BOOL hook_AXSettings_axLimit(id self, SEL _cmd) {
    return gHZ.hzEnabled ? NO : orig_AXSettings_axLimit(self, _cmd);
}

static void P120HookBackboarddExtras(void) {
    SEL sel = @selector(accessibilityFrameRateLimitEnabled);
    Class c1 = NSClassFromString(@"CAWindowServerDisplay");
    if (c1 && class_getInstanceMethod(c1, sel)) {
        MSHookMessageEx(c1, sel, (IMP)hook_CAWSD_axLimit, (IMP *)&orig_CAWSD_axLimit);
    }
    Class c2 = NSClassFromString(@"CADisplay");
    if (c2 && class_getInstanceMethod(c2, sel)) {
        MSHookMessageEx(c2, sel, (IMP)hook_CADisplay_axLimit, (IMP *)&orig_CADisplay_axLimit);
    }
    Class c3 = NSClassFromString(@"AXSettings");
    if (c3 && class_getInstanceMethod(c3, sel)) {
        MSHookMessageEx(c3, sel, (IMP)hook_AXSettings_axLimit, (IMP *)&orig_AXSettings_axLimit);
    }
}

#pragma mark - Group 4: replayd (High-FPS Screen Recording)

%group replayd

%hook AVAssetWriterInput

- (instancetype)initWithMediaType:(AVMediaType)mediaType
                   outputSettings:(NSDictionary<NSString *, id> *)outputSettings {
    if (gHZ.replayd120 &&
        [mediaType isEqualToString:AVMediaTypeVideo] &&
        outputSettings != nil) {
        NSMutableDictionary *newSettings = [outputSettings mutableCopy];
        NSMutableDictionary *comp = [outputSettings[AVVideoCompressionPropertiesKey] mutableCopy];
        if (!comp) comp = [NSMutableDictionary dictionary];

        NSInteger targetFPS = MAX((NSInteger)gHZ.replaydFPS, 60);
        comp[AVVideoExpectedSourceFrameRateKey] = @(targetFPS);
        comp[AVVideoMaxKeyFrameIntervalKey]     = @(targetFPS);

        NSNumber *origBitrate = comp[AVVideoAverageBitRateKey];
        if (targetFPS > 60) {
            double scaled = origBitrate ? [origBitrate doubleValue] * ((double)targetFPS / 60.0) : 20000000.0;
            if (scaled < 18000000.0) scaled = 18000000.0;
            comp[AVVideoAverageBitRateKey] = @((NSInteger)scaled);
        }
        newSettings[AVVideoCompressionPropertiesKey] = comp;
        return %orig(mediaType, newSettings);
    }
    return %orig;
}

%end

%end

#pragma mark - Constructor

%ctor {
    @autoreleasepool {
        char ***argvp = _NSGetArgv();
        const char *argv0 = (argvp && *argvp && **argvp) ? **argvp : "";
        const char *procName = strrchr(argv0, '/');
        procName = procName ? (procName + 1) : argv0;
        NSString *bundleID = [NSBundle mainBundle].bundleIdentifier ?: @"";

        notify_register_check(kP120NotifyCPU, &gCPUToken);
        notify_register_check(kP120NotifyHZ, &gHZToken);

        // 1. thermalmonitord：仅启用温控与档位锁频
        if (strcmp(procName, "thermalmonitord") == 0) {
            int cbToken = 0;
            notify_register_dispatch(kP120NotifyCPU, &cbToken, dispatch_get_main_queue(), ^(int token) {
                P120ApplyThermalMode();
            });
            %init(thermalmonitord);
            return;
        }

        // 2. replayd：仅启用高帧率录屏
        if (strcmp(procName, "replayd") == 0) {
            P120RefreshHZFromNotify();
            NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:jbroot(kP120PrefsRelPath)];
            if (disk) P120ParseDict(disk, NULL, &gHZ);

            int hzCb = 0;
            notify_register_dispatch(kP120NotifyHZ, &hzCb, dispatch_get_main_queue(), ^(int token) {
                P120RefreshHZFromNotify();
            });
            %init(replayd);
            return;
        }

        // 3. 系统设置进程不挂帧率 Hook
        if ([bundleID isEqualToString:@"com.apple.Preferences"]) {
            return;
        }

        // 4. SpringBoard / backboardd / 已勾选第三方 App：统一进入 120Hz 解锁
        if (strcmp(procName, "SpringBoard") == 0 || [bundleID isEqualToString:@"com.apple.springboard"]) {
            P120PublishPrefsFromDisk();

            int prefToken = 0;
            notify_register_dispatch(kP120NotifyChanged, &prefToken, dispatch_get_main_queue(), ^(int token) {
                P120PublishPrefsFromDisk();
            });
            int syncToken = 0;
            notify_register_dispatch(kP120NotifySyncReq, &syncToken, dispatch_get_main_queue(), ^(int token) {
                P120PublishPrefsFromDisk();
            });

            gAllowPowerSpoof = NO;
        } else {
            P120RefreshHZFromNotify();
            int hzCb = 0;
            notify_register_dispatch(kP120NotifyHZ, &hzCb, dispatch_get_main_queue(), ^(int token) {
                P120RefreshHZFromNotify();
            });

            gAllowPowerSpoof = YES;

            if (strcmp(procName, "backboardd") == 0) {
                NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:jbroot(kP120PrefsRelPath)];
                if (disk) P120ParseDict(disk, NULL, &gHZ);
                P120HookBackboarddExtras();
            }
        }

        %init(FrameRateUnlock);
    }
}
