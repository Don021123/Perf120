#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <substrate.h>
#import <roothide.h>
#import <notify.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <string.h>
#import "SharedConfig.h"

extern char ***_NSGetArgv(void);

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
        // 请求 SpringBoard 推送最新持久化状态（防止 thermalmonitord 先于桌面启动）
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

- (void)dealloc {
    if (gCurrentProduct == self) {
        gCurrentProduct = nil;
    }
    %orig;
}

%end

%end

#pragma mark - Group 2: 120Hz Unlock (Apps / SpringBoard / backboardd)

static inline CAFrameRateRange P120UpgradeRange(CAFrameRateRange range) {
    if (!gHZ.hzEnabled) return range;
    // 保留极低帧率定时器（例如 1~30Hz 省电/视频播放），升级 60Hz+ 交互刷新率
    if (range.maximum == 0.0f || range.maximum >= 55.0f) {
        float minVal = (float)gHZ.minFPS;
        float maxVal = (float)gHZ.maxFPS;
        if (minVal > maxVal) minVal = maxVal;
        range.minimum   = MAX(range.minimum, minVal);
        range.maximum   = MAX(range.maximum, maxVal);
        range.preferred = maxVal;
    }
    return range;
}

static CAFrameRateRange (*orig_CAFrameRateRangeMake)(float minimum, float maximum, float preferred);
static CAFrameRateRange hook_CAFrameRateRangeMake(float minimum, float maximum, float preferred) {
    CAFrameRateRange r = orig_CAFrameRateRangeMake(minimum, maximum, preferred);
    return P120UpgradeRange(r);
}

%group FrameRateUnlock

%hook CADisplayLink

- (void)setPreferredFrameRateRange:(CAFrameRateRange)preferredFrameRateRange {
    %orig(P120UpgradeRange(preferredFrameRateRange));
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
    %orig(P120UpgradeRange(preferredFrameRateRange));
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
        char *argv0 = **_NSGetArgv();
        const char *procName = argv0 ? strrchr(argv0, '/') : NULL;
        procName = procName ? (procName + 1) : (argv0 ? argv0 : "");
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

        // 2. SpringBoard：作为配置广播中心 + 桌面 120Hz（不伪装低电量状态栏）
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
            void *sym = dlsym(RTLD_DEFAULT, "CAFrameRateRangeMake");
            if (sym) MSHookFunction(sym, (void *)hook_CAFrameRateRangeMake, (void **)&orig_CAFrameRateRangeMake);
            %init(FrameRateUnlock);
            return;
        }

        // 3. replayd：高帧率录屏
        if (strcmp(procName, "replayd") == 0) {
            P120RefreshHZFromNotify();
            // 回退读取磁盘配置（防止早于 SpringBoard 启动）
            NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:jbroot(kP120PrefsRelPath)];
            if (disk) P120ParseDict(disk, NULL, &gHZ);

            int hzCb = 0;
            notify_register_dispatch(kP120NotifyHZ, &hzCb, dispatch_get_main_queue(), ^(int token) {
                P120RefreshHZFromNotify();
            });
            %init(replayd);
            return;
        }

        // 4. backboardd 与第三方已勾选 App：120Hz 解锁
        P120RefreshHZFromNotify();
        int hzCb = 0;
        notify_register_dispatch(kP120NotifyHZ, &hzCb, dispatch_get_main_queue(), ^(int token) {
            P120RefreshHZFromNotify();
        });

        BOOL isPrefs = [bundleID isEqualToString:@"com.apple.Preferences"];
        gAllowPowerSpoof = !isPrefs;

        if (strcmp(procName, "backboardd") == 0) {
            NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:jbroot(kP120PrefsRelPath)];
            if (disk) P120ParseDict(disk, NULL, &gHZ);
            P120HookBackboarddExtras();
        }

        void *sym = dlsym(RTLD_DEFAULT, "CAFrameRateRangeMake");
        if (sym) {
            MSHookFunction(sym, (void *)hook_CAFrameRateRangeMake, (void **)&orig_CAFrameRateRangeMake);
        }
        %init(FrameRateUnlock);
    }
}
