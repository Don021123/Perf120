#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface THAppEntry : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, strong, nullable) UIImage *icon;
@end

@interface THTelemetry : NSObject
@property (nonatomic, copy) NSString *deviceMachine;
@property (nonatomic, assign) double batteryTempC;
@property (nonatomic, assign) double instantPowerW;
@property (nonatomic, assign) NSInteger batteryPercent;
@property (nonatomic, assign) BOOL isCharging;
@property (nonatomic, assign) NSInteger maxScreenFPS;
@property (nonatomic, copy) NSString *thermalStateText;
@property (nonatomic, strong) UIColor *thermalStateColor;
@end

@interface THConfigManager : NSObject

+ (instancetype)shared;

- (NSString *)prefsFilePath;
- (NSMutableDictionary<NSString *, id> *)loadConfig;
- (BOOL)saveConfig:(NSDictionary<NSString *, id> *)config
     notifyThermal:(BOOL)notifyThermal
     notifyDisplay:(BOOL)notifyDisplay
             error:(NSError **)error;

- (THTelemetry *)readTelemetry;
- (NSArray<THAppEntry *> *)installedUserApps;
- (BOOL)respring;

@end

NS_ASSUME_NONNULL_END
