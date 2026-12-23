#import "P120RootListController.h"
#import "../SharedConfig.h"
#import <roothide.h>
#import <dlfcn.h>
#import <spawn.h>
#import <mach/mach.h>
#import <notify.h>

extern char **environ;

typedef void (*CARenderServerSetDebugOptionFn)(mach_port_t port, int key, int value);
typedef int  (*CARenderServerGetDebugOptionFn)(mach_port_t port, int key);
typedef void (*CARenderServerSetDebugValueFn)(mach_port_t port, int key, int value);

@implementation P120RootListController

+ (void)initialize {
    if (self == [P120RootListController class]) {
        // 动态加载 AltList，避免编译期依赖外部 Framework
        dlopen(jbroot("/Library/Frameworks/AltList.framework/AltList"), RTLD_NOW);
    }
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 从 AltList 子页返回时，立即同步动态 Filter 列表
    [self syncFilterPlistAndNotify];
}

- (NSMutableDictionary *)loadPrefsDict {
    NSString *path = jbroot(kP120PrefsRelPath);
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path];
    return dict ?: [NSMutableDictionary dictionary];
}

- (void)savePrefsDict:(NSDictionary *)dict {
    NSString *path = jbroot(kP120PrefsRelPath);
    [dict writeToFile:path atomically:YES];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    NSDictionary *dict = [self loadPrefsDict];
    if (key && dict[key] != nil) {
        return dict[key];
    }
    return [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return;

    NSMutableDictionary *dict = [self loadPrefsDict];
    if (value) {
        dict[key] = value;
    } else {
        [dict removeObjectForKey:key];
    }
    [self savePrefsDict:dict];
    [self syncFilterPlistAndNotify];
}

- (void)syncFilterPlistAndNotify {
    NSDictionary *dict = [self loadPrefsDict];

    // 1. 通过 Darwin notify 立即广播最新 CPU 与 120Hz 配置
    P120CPUConfig cpuCfg;
    P120HZConfig hzCfg;
    P120ParseDict(dict, &cpuCfg, &hzCfg);

    int cpuTok = NOTIFY_TOKEN_INVALID;
    if (notify_register_check(kP120NotifyCPU, &cpuTok) == NOTIFY_STATUS_OK) {
        notify_set_state(cpuTok, P120PackCPU(cpuCfg));
        notify_post(kP120NotifyCPU);
        notify_cancel(cpuTok);
    }
    int hzTok = NOTIFY_TOKEN_INVALID;
    if (notify_register_check(kP120NotifyHZ, &hzTok) == NOTIFY_STATUS_OK) {
        notify_set_state(hzTok, P120PackHZ(hzCfg));
        notify_post(kP120NotifyHZ);
        notify_cancel(hzTok);
    }
    notify_post(kP120NotifyChanged);

    // 2. 更新 var/mobile/Perf120/0Perf120.plist（动态写入勾选的第三方 App）
    NSMutableOrderedSet<NSString *> *bundles = [NSMutableOrderedSet orderedSetWithArray:@[
        @"com.apple.springboard",
        @"com.apple.Preferences"
    ]];
    NSArray *selectedApps = dict[@"enabledApps"];
    if ([selectedApps isKindOfClass:[NSArray class]]) {
        for (id item in selectedApps) {
            if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
                [bundles addObject:item];
            }
        }
    }

    NSDictionary *filterRoot = @{
        @"Filter": @{
            @"Mode": @"Any",
            @"Bundles": [bundles array],
            @"Executables": @[
                @"SpringBoard",
                @"backboardd",
                @"replayd",
                @"thermalmonitord"
            ]
        }
    };

    NSString *filterPath = jbroot(kP120FilterRelPath);
    NSString *dir = [filterPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [filterRoot writeToFile:filterPath atomically:YES];
}

#pragma mark - QuartzCore Native Refresh Rate HUD

- (id)getCAHUDEnabled:(PSSpecifier *)specifier {
    CARenderServerGetDebugOptionFn getOpt =
        (CARenderServerGetDebugOptionFn)dlsym(RTLD_DEFAULT, "CARenderServerGetDebugOption");
    if (getOpt) {
        return @(getOpt(0, P120_CA_HUD_OPTION_KEY) != 0);
    }
    return [self readPreferenceValue:specifier];
}

- (void)setCAHUDEnabled:(id)value specifier:(PSSpecifier *)specifier {
    BOOL enabled = [value boolValue];
    [self setPreferenceValue:@(enabled) specifier:specifier];

    CARenderServerSetDebugOptionFn setOpt =
        (CARenderServerSetDebugOptionFn)dlsym(RTLD_DEFAULT, "CARenderServerSetDebugOption");
    CARenderServerSetDebugValueFn setVal =
        (CARenderServerSetDebugValueFn)dlsym(RTLD_DEFAULT, "CARenderServerSetDebugValue");

    if (setOpt) {
        setOpt(0, P120_CA_HUD_OPTION_KEY, enabled ? 1 : 0);
    }
    if (setVal) {
        setVal(0, P120_CA_HUD_VALUE_KEY, enabled ? 1 : 0);
    }
}

#pragma mark - Process Actions

- (void)runBin:(const char *)relPath args:(char *const[])argv {
    pid_t pid = 0;
    const char *fullPath = jbroot(relPath);
    posix_spawn(&pid, fullPath, NULL, NULL, argv, environ);
}

- (void)restartReplayd {
    char *const argv[] = { "killall", "-9", "replayd", NULL };
    [self runBin:"/usr/bin/killall" args:argv];
}

- (void)restartReplayd {
    char *const argv[] = { (char *)"killall", (char *)"-9", (char *)"replayd", NULL };
    [self runBin:"/usr/bin/killall" args:argv];
}

- (void)respringDevice {
    NSString *sbreload = jbroot(@"/usr/bin/sbreload");
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:sbreload]) {
        char *const argv[] = { (char *)"sbreload", NULL };
        [self runBin:"/usr/bin/sbreload" args:argv];
    } else {
        char *const argv[] = { (char *)"killall", (char *)"-9", (char *)"SpringBoard", NULL };
        [self runBin:"/usr/bin/killall" args:argv];
    }
}

@end
