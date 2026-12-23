#ifndef P120_SHARED_CONFIG_H
#define P120_SHARED_CONFIG_H

#import <Foundation/Foundation.h>
#import <notify.h>
#import <stdint.h>

static NSString *const kP120PrefsDomain       = @"com.custom.perf120";
static NSString *const kP120PrefsRelPath      = @"/var/mobile/Library/Preferences/com.custom.perf120.plist";
static NSString *const kP120FilterRelPath     = @"/var/mobile/Perf120/0Perf120.plist";

static const char *const kP120NotifyCPU       = "com.custom.perf120.cpu_state";
static const char *const kP120NotifyHZ        = "com.custom.perf120.hz_state";
static const char *const kP120NotifySyncReq   = "com.custom.perf120.sync_req";
static const char *const kP120NotifyChanged   = "com.custom.perf120.prefs_changed";

// QuartzCore 调试面板 Key（不同 iOS 15-17 小版本可能略有差异，按需调整）
#define P120_CA_HUD_OPTION_KEY 0x16
#define P120_CA_HUD_VALUE_KEY  0

typedef NS_ENUM(uint8_t, P120ThermalMode) {
    P120ThermalOff      = 0, // 跟随系统原厂温控
    P120ThermalNominal  = 1, // 解除温控（常温模拟，满血不降频）
    P120ThermalLight    = 2, // 轻度限频
    P120ThermalModerate = 3, // 中度限频
    P120ThermalHeavy    = 4, // 重度锁频（低电量省电档）
};

static inline NSString *P120ThermalString(uint8_t mode) {
    switch (mode) {
        case P120ThermalNominal:  return @"nominal";
        case P120ThermalLight:    return @"light";
        case P120ThermalModerate: return @"moderate";
        case P120ThermalHeavy:    return @"heavy";
        default:                  return @"off";
    }
}

typedef struct {
    BOOL cpuEnabled;
    uint8_t thermalMode;
} P120CPUConfig;

typedef struct {
    BOOL hzEnabled;
    uint8_t minFPS;
    uint8_t maxFPS;
    BOOL bypassLowPower;
    BOOL bypassThermal;
    BOOL replayd120;
    uint8_t replaydFPS;
} P120HZConfig;

static inline uint64_t P120PackCPU(P120CPUConfig cfg) {
    uint64_t v = 0;
    v |= (uint64_t)(cfg.thermalMode & 0x0F);
    v |= (uint64_t)(cfg.cpuEnabled ? 1 : 0) << 4;
    return v;
}

static inline P120CPUConfig P120UnpackCPU(uint64_t v) {
    P120CPUConfig cfg;
    cfg.thermalMode = (uint8_t)(v & 0x0F);
    cfg.cpuEnabled  = ((v >> 4) & 0x01) != 0;
    return cfg;
}

static inline uint64_t P120PackHZ(P120HZConfig cfg) {
    uint64_t v = 0;
    v |= (uint64_t)(cfg.hzEnabled ? 1 : 0);
    v |= (uint64_t)(cfg.minFPS & 0xFF) << 1;
    v |= (uint64_t)(cfg.maxFPS & 0xFF) << 9;
    v |= (uint64_t)(cfg.bypassLowPower ? 1 : 0) << 17;
    v |= (uint64_t)(cfg.bypassThermal ? 1 : 0) << 18;
    v |= (uint64_t)(cfg.replayd120 ? 1 : 0) << 19;
    v |= (uint64_t)(cfg.replaydFPS & 0xFF) << 20;
    return v;
}

static inline P120HZConfig P120UnpackHZ(uint64_t v) {
    P120HZConfig cfg;
    cfg.hzEnabled      = (v & 0x01) != 0;
    cfg.minFPS         = (uint8_t)((v >> 1) & 0xFF);
    cfg.maxFPS         = (uint8_t)((v >> 9) & 0xFF);
    cfg.bypassLowPower = ((v >> 17) & 0x01) != 0;
    cfg.bypassThermal  = ((v >> 18) & 0x01) != 0;
    cfg.replayd120     = ((v >> 19) & 0x01) != 0;
    cfg.replaydFPS     = (uint8_t)((v >> 20) & 0xFF);
    if (cfg.minFPS == 0) cfg.minFPS = 80;
    if (cfg.maxFPS == 0) cfg.maxFPS = 120;
    if (cfg.replaydFPS == 0) cfg.replaydFPS = 120;
    return cfg;
}

static inline void P120ParseDict(NSDictionary *dict, P120CPUConfig *outCPU, P120HZConfig *outHZ) {
    if (outCPU) {
        outCPU->cpuEnabled  = dict[@"cpuEnabled"] ? [dict[@"cpuEnabled"] boolValue] : NO;
        outCPU->thermalMode = dict[@"thermalMode"] ? (uint8_t)[dict[@"thermalMode"] unsignedIntValue] : P120ThermalOff;
    }
    if (outHZ) {
        outHZ->hzEnabled      = dict[@"hzEnabled"] ? [dict[@"hzEnabled"] boolValue] : YES;
        outHZ->minFPS         = dict[@"minFPS"] ? (uint8_t)[dict[@"minFPS"] unsignedIntValue] : 80;
        outHZ->maxFPS         = 120;
        outHZ->bypassLowPower = dict[@"bypassLowPower"] ? [dict[@"bypassLowPower"] boolValue] : YES;
        outHZ->bypassThermal  = dict[@"bypassThermal"] ? [dict[@"bypassThermal"] boolValue] : YES;
        outHZ->replayd120     = dict[@"replayd120"] ? [dict[@"replayd120"] boolValue] : YES;
        outHZ->replaydFPS     = dict[@"replaydFPS"] ? (uint8_t)[dict[@"replaydFPS"] unsignedIntValue] : 120;
    }
}

#endif
