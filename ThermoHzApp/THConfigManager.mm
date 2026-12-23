#import "THConfigManager.h"
#import <objc/message.h>
#import <dlfcn.h>
#import <spawn.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <roothide.h>

extern char **environ;

@implementation THAppEntry
@end

@implementation THTelemetry
@end

static NSString *const kPrefsVirtualPath = @"/var/mobile/Library/Preferences/com.custom.thermohz.plist";
static CFStringRef const kNotifyApplyThermal = CFSTR("com.custom.thermohz.applyThermal");
static CFStringRef const kNotifyApplyDisplay = CFSTR("com.custom.thermohz.applyDisplay");

static NSString *readSysctlStr(const char *name) {
    size_t sz = 0;
    if (sysctlbyname(name, NULL, &sz, NULL, 0) != 0 || sz == 0) return @"iPhone";
    char *buf = (char *)malloc(sz);
    if (!buf) return @"iPhone";
    NSString *out = @"iPhone";
    if (sysctlbyname(name, buf, &sz, NULL, 0) == 0) {
        out = [NSString stringWithUTF8String:buf] ?: @"iPhone";
    }
    free(buf);
    return out;
}

@implementation THConfigManager

+ (instancetype)shared {
    static THConfigManager *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[THConfigManager alloc] init];
    });
    return inst;
}

- (NSString *)prefsFilePath {
    return jbroot(kPrefsVirtualPath);
}

- (NSMutableDictionary<NSString *, id> *)defaultConfig {
    return [@{
        @"thermalEnabled": @YES,
        @"thermalBypass": @YES,
        @"antiDimming": @YES,
        @"thermalMode": @"nominal",
        @"hzEnabled": @YES,
        @"hzScope": @(1),
        @"hzTarget": @(120),
        @"hzLockMin80": @NO,
        @"hzBypassLPM": @YES,
        @"hzBypassThermal": @YES,
        @"hzUnlockReplay": @YES,
        @"hzApps": @{},
    } mutableCopy];
}

- (NSMutableDictionary<NSString *, id> *)loadConfig {
    NSMutableDictionary *merged = [self defaultConfig];
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:[self prefsFilePath]];
    if ([disk isKindOfClass:[NSDictionary class]]) {
        [merged addEntriesFromDictionary:disk];
    }
    return merged;
}

- (BOOL)saveConfig:(NSDictionary<NSString *, id> *)config
     notifyThermal:(BOOL)notifyThermal
     notifyDisplay:(BOOL)notifyDisplay
             error:(NSError **)error {
    NSString *path = [self prefsFilePath];
    NSString *dir = [path stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];

    if (![fm fileExistsAtPath:dir]) {
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:error]) {
            return NO;
        }
    }

    NSData *data = [NSPropertyListSerialization dataWithPropertyList:config
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:error];
    if (!data) return NO;
    if (![data writeToFile:path options:NSDataWritingAtomic error:error]) {
        return NO;
    }

    chmod(path.fileSystemRepresentation, 0644);
    [fm setAttributes:@{ NSFilePosixPermissions: @(0644) } ofItemAtPath:path error:nil];

    CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
    if (notifyThermal) {
        CFNotificationCenterPostNotification(center, kNotifyApplyThermal, NULL, NULL, true);
    }
    if (notifyDisplay) {
        CFNotificationCenterPostNotification(center, kNotifyApplyDisplay, NULL, NULL, true);
    }
    return YES;
}

// 通过动态加载 IOKit 读取电池温度与实时充放电功率（不强依赖 SDK 私有头文件）
- (THTelemetry *)readTelemetry {
    THTelemetry *t = [[THTelemetry alloc] init];
    t.deviceMachine = readSysctlStr("hw.machine");
    t.maxScreenFPS = [UIScreen mainScreen].maximumFramesPerSecond;
    t.batteryTempC = -1.0;
    t.instantPowerW = 0.0;
    t.batteryPercent = -1;

    switch ([NSProcessInfo processInfo].thermalState) {
        case NSProcessInfoThermalStateNominal:
            t.thermalStateText = @"正常 (Nominal)";
            t.thermalStateColor = [UIColor systemGreenColor];
            break;
        case NSProcessInfoThermalStateFair:
            t.thermalStateText = @"轻度 (Fair)";
            t.thermalStateColor = [UIColor systemYellowColor];
            break;
        case NSProcessInfoThermalStateSerious:
            t.thermalStateText = @"中度 (Serious)";
            t.thermalStateColor = [UIColor systemOrangeColor];
            break;
        case NSProcessInfoThermalStateCritical:
            t.thermalStateText = @"重度 (Critical)";
            t.thermalStateColor = [UIColor systemRedColor];
            break;
    }

    void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (io) {
        typedef CFMutableDictionaryRef (*MatchFn)(const char *);
        typedef uint32_t (*GetSvcFn)(uint32_t, CFDictionaryRef);
        typedef CFTypeRef (*CopyPropFn)(uint32_t, CFStringRef, CFAllocatorRef, uint32_t);
        typedef int (*RelFn)(uint32_t);

        MatchFn fnMatch = (MatchFn)dlsym(io, "IOServiceMatching");
        GetSvcFn fnGetSvc = (GetSvcFn)dlsym(io, "IOServiceGetMatchingService");
        CopyPropFn fnCopy = (CopyPropFn)dlsym(io, "IORegistryEntryCreateCFProperty");
        RelFn fnRel = (RelFn)dlsym(io, "IOObjectRelease");

        if (fnMatch && fnGetSvc && fnCopy && fnRel) {
            uint32_t svc = fnGetSvc(0, fnMatch("IOPMPowerSource"));
            if (svc) {
                CFTypeRef tempRef = fnCopy(svc, CFSTR("Temperature"), kCFAllocatorDefault, 0);
                if (tempRef && CFGetTypeID(tempRef) == CFNumberGetTypeID()) {
                    int rawTemp = 0;
                    CFNumberGetValue((CFNumberRef)tempRef, kCFNumberIntType, &rawTemp);
                    if (rawTemp > 0) t.batteryTempC = rawTemp / 100.0;
                }
                if (tempRef) CFRelease(tempRef);

                CFTypeRef capRef = fnCopy(svc, CFSTR("CurrentCapacity"), kCFAllocatorDefault, 0);
                if (capRef && CFGetTypeID(capRef) == CFNumberGetTypeID()) {
                    int cap = -1;
                    CFNumberGetValue((CFNumberRef)capRef, kCFNumberIntType, &cap);
                    t.batteryPercent = cap;
                }
                if (capRef) CFRelease(capRef);

                CFTypeRef chgRef = fnCopy(svc, CFSTR("IsCharging"), kCFAllocatorDefault, 0);
                if (chgRef && CFGetTypeID(chgRef) == CFBooleanGetTypeID()) {
                    t.isCharging = CFBooleanGetValue((CFBooleanRef)chgRef);
                }
                if (chgRef) CFRelease(chgRef);

                int mv = 0;
                int64_t ma = 0;
                CFTypeRef voltRef = fnCopy(svc, CFSTR("Voltage"), kCFAllocatorDefault, 0);
                if (voltRef && CFGetTypeID(voltRef) == CFNumberGetTypeID()) {
                    CFNumberGetValue((CFNumberRef)voltRef, kCFNumberIntType, &mv);
                }
                if (voltRef) CFRelease(voltRef);

                CFTypeRef ampRef = fnCopy(svc, CFSTR("InstantAmperage"), kCFAllocatorDefault, 0);
                if (!ampRef) ampRef = fnCopy(svc, CFSTR("Amperage"), kCFAllocatorDefault, 0);
                if (ampRef && CFGetTypeID(ampRef) == CFNumberGetTypeID()) {
                    CFNumberGetValue((CFNumberRef)ampRef, kCFNumberSInt64Type, &ma);
                }
                if (ampRef) CFRelease(ampRef);

                if (mv > 0 && ma != 0) {
                    t.instantPowerW = ((double)mv * (double)ma) / 1000000.0;
                }
                fnRel(svc);
            }
        }
    }

    if (t.batteryPercent < 0) {
        [UIDevice currentDevice].batteryMonitoringEnabled = YES;
        float lvl = [UIDevice currentDevice].batteryLevel;
        if (lvl >= 0) t.batteryPercent = (NSInteger)(lvl * 100.0f);
    }

    return t;
}

static UIImage *loadIconForBundleID(NSString *bundleID) {
    SEL iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:iconSel]) {
        typedef UIImage *(*AppIconFn)(id, SEL, NSString *, NSInteger, CGFloat);
        IMP imp = [UIImage methodForSelector:iconSel];
        if (imp) {
            AppIconFn fn = (AppIconFn)imp;
            @try {
                return fn([UIImage class], iconSel, bundleID, 2, [UIScreen mainScreen].scale);
            } @catch (NSException *e) {
                return nil;
            }
        }
    }
    return nil;
}

- (NSArray<THAppEntry *> *)installedUserApps {
    NSMutableArray<THAppEntry *> *list = [NSMutableArray array];
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsClass) return list;

    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL allAppsSel = NSSelectorFromString(@"allInstalledApplications");
    if (![wsClass respondsToSelector:defaultSel]) return list;

    id ws = ((id (*)(id, SEL))objc_msgSend)(wsClass, defaultSel);
    if (!ws || ![ws respondsToSelector:allAppsSel]) return list;

    NSArray *apps = nil;
    @try {
        apps = ((id (*)(id, SEL))objc_msgSend)(ws, allAppsSel);
    } @catch (NSException *e) {
        return list;
    }

    for (id proxy in apps) {
        @try {
            NSString *bid = [proxy valueForKey:@"applicationIdentifier"];
            if (![bid isKindOfClass:[NSString class]] || !bid.length) continue;
            if ([bid isEqualToString:@"com.custom.thermohz.app"]) continue;

            NSString *appType = [proxy valueForKey:@"applicationType"];
            if ([appType isKindOfClass:[NSString class]] && [appType isEqualToString:@"System"]) {
                // 仅保留少量常见系统 App（Safari / 相册 / 设置），过滤隐藏系统组件
                if (![@[@"com.apple.mobilesafari", @"com.apple.mobileslideshow", @"com.apple.Preferences"] containsObject:bid]) {
                    continue;
                }
            }

            NSString *name = [proxy valueForKey:@"localizedName"];
            if (![name isKindOfClass:[NSString class]] || !name.length) {
                name = [proxy valueForKey:@"itemName"];
            }
            if (![name isKindOfClass:[NSString class]] || !name.length) name = bid;

            THAppEntry *entry = [[THAppEntry alloc] init];
            entry.bundleID = bid;
            entry.displayName = name;
            entry.icon = loadIconForBundleID(bid);
            [list addObject:entry];
        } @catch (NSException *e) {
            continue;
        }
    }

    [list sortUsingComparator:^NSComparisonResult(THAppEntry *a, THAppEntry *b) {
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];
    return list;
}

- (BOOL)respring {
    NSString *sbreloadPath = jbroot(@"/usr/bin/sbreload");
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:sbreloadPath]) {
        pid_t pid = 0;
        const char *args[] = { sbreloadPath.fileSystemRepresentation, NULL };
        if (posix_spawn(&pid, args[0], NULL, NULL, (char *const *)args, environ) == 0) {
            return YES;
        }
    }
    NSString *killallPath = jbroot(@"/usr/bin/killall");
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:killallPath]) {
        pid_t pid = 0;
        const char *args[] = { killallPath.fileSystemRepresentation, "-9", "SpringBoard", NULL };
        if (posix_spawn(&pid, args[0], NULL, NULL, (char *const *)args, environ) == 0) {
            return YES;
        }
    }
    return NO;
}

@end
