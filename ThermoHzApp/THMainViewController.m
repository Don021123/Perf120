#import "THMainViewController.h"
#import <math.h>
#import "THConfigManager.h"
#import "THAppPickerViewController.h"

typedef NS_ENUM(NSInteger, THSection) {
    THSectionTelemetry = 0,
    THSectionThermal,
    THSectionDisplay,
    THSectionActions,
    THSectionCount
};

@interface THMainViewController ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *config;
@property (nonatomic, strong) THTelemetry *telemetry;
@property (nonatomic, strong) NSTimer *refreshTimer;

@property (nonatomic, strong) UISwitch *swThermalEnabled;
@property (nonatomic, strong) UISwitch *swThermalBypass;
@property (nonatomic, strong) UISwitch *swAntiDimming;
@property (nonatomic, strong) UISegmentedControl *segThermalMode;

@property (nonatomic, strong) UISwitch *swHzEnabled;
@property (nonatomic, strong) UISegmentedControl *segHzScope;
@property (nonatomic, strong) UISegmentedControl *segHzTarget;
@property (nonatomic, strong) UISwitch *swHzLockMin80;
@property (nonatomic, strong) UISwitch *swHzBypassLPM;
@property (nonatomic, strong) UISwitch *swHzBypassThermal;
@property (nonatomic, strong) UISwitch *swHzUnlockReplay;
@end

@implementation THMainViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"ThermoHz";

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                           target:self
                                                                                           action:@selector(refreshTelemetry)];

    self.config = [[THConfigManager shared] loadConfig];
    [self setupControls];
    [self refreshTelemetry];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.config = [[THConfigManager shared] loadConfig];
    [self syncControlsFromConfig];
    [self refreshTelemetry];

    [self.refreshTimer invalidate];
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                         target:self
                                                       selector:@selector(refreshTelemetry)
                                                       userInfo:nil
                                                        repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
}

- (void)setupControls {
    self.swThermalEnabled = [[UISwitch alloc] init];
    [self.swThermalEnabled addTarget:self action:@selector(onThermalChanged) forControlEvents:UIControlEventValueChanged];

    self.swThermalBypass = [[UISwitch alloc] init];
    [self.swThermalBypass addTarget:self action:@selector(onThermalChanged) forControlEvents:UIControlEventValueChanged];

    self.swAntiDimming = [[UISwitch alloc] init];
    [self.swAntiDimming addTarget:self action:@selector(onThermalChanged) forControlEvents:UIControlEventValueChanged];

    self.segThermalMode = [[UISegmentedControl alloc] initWithItems:@[@"满血", @"轻度", @"中度", @"低频"]];
    [self.segThermalMode addTarget:self action:@selector(onThermalModeChanged) forControlEvents:UIControlEventValueChanged];

    self.swHzEnabled = [[UISwitch alloc] init];
    [self.swHzEnabled addTarget:self action:@selector(onDisplayChanged) forControlEvents:UIControlEventValueChanged];

    self.segHzScope = [[UISegmentedControl alloc] initWithItems:@[@"仅白名单", @"全局"]];
    [self.segHzScope addTarget:self action:@selector(onDisplayChanged) forControlEvents:UIControlEventValueChanged];

    self.segHzTarget = [[UISegmentedControl alloc] initWithItems:@[@"120", @"90", @"80", @"60"]];
    [self.segHzTarget addTarget:self action:@selector(onDisplayChanged) forControlEvents:UIControlEventValueChanged];

    self.swHzLockMin80 = [[UISwitch alloc] init];
    [self.swHzLockMin80 addTarget:self action:@selector(onDisplayChanged) forControlEvents:UIControlEventValueChanged];

    self.swHzBypassLPM = [[UISwitch alloc] init];
    [self.swHzBypassLPM addTarget:self action:@selector(onDisplayChanged) forControlEvents:UIControlEventValueChanged];

    self.swHzBypassThermal = [[UISwitch alloc] init];
    [self.swHzBypassThermal addTarget:self action:@selector(onDisplayChanged) forControlEvents:UIControlEventValueChanged];

    self.swHzUnlockReplay = [[UISwitch alloc] init];
    [self.swHzUnlockReplay addTarget:self action:@selector(onDisplayChanged) forControlEvents:UIControlEventValueChanged];

    [self syncControlsFromConfig];
}

- (void)syncControlsFromConfig {
    self.swThermalEnabled.on = [self.config[@"thermalEnabled"] boolValue];
    self.swThermalBypass.on = [self.config[@"thermalBypass"] boolValue];
    self.swAntiDimming.on = [self.config[@"antiDimming"] boolValue];

    NSString *mode = self.config[@"thermalMode"] ?: @"nominal";
    NSArray *modes = @[@"nominal", @"light", @"moderate", @"heavy"];
    NSUInteger mIdx = [modes indexOfObject:mode];
    self.segThermalMode.selectedSegmentIndex = (mIdx == NSNotFound) ? 0 : (NSInteger)mIdx;

    self.swHzEnabled.on = [self.config[@"hzEnabled"] boolValue];
    self.segHzScope.selectedSegmentIndex = ([self.config[@"hzScope"] integerValue] == 0) ? 0 : 1;

    NSInteger target = [self.config[@"hzTarget"] integerValue];
    if (target == 90) self.segHzTarget.selectedSegmentIndex = 1;
    else if (target == 80) self.segHzTarget.selectedSegmentIndex = 2;
    else if (target == 60) self.segHzTarget.selectedSegmentIndex = 3;
    else self.segHzTarget.selectedSegmentIndex = 0;

    self.swHzLockMin80.on = [self.config[@"hzLockMin80"] boolValue];
    self.swHzBypassLPM.on = [self.config[@"hzBypassLPM"] boolValue];
    self.swHzBypassThermal.on = [self.config[@"hzBypassThermal"] boolValue];
    self.swHzUnlockReplay.on = [self.config[@"hzUnlockReplay"] boolValue];
}

- (void)refreshTelemetry {
    self.telemetry = [[THConfigManager shared] readTelemetry];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:THSectionTelemetry]
                  withRowAnimation:UITableViewRowAnimationNone];
}

- (void)persistThermal:(BOOL)nThermal display:(BOOL)nDisplay {
    self.config[@"thermalEnabled"] = @(self.swThermalEnabled.isOn);
    self.config[@"thermalBypass"] = @(self.swThermalBypass.isOn);
    self.config[@"antiDimming"] = @(self.swAntiDimming.isOn);

    NSArray *modes = @[@"nominal", @"light", @"moderate", @"heavy"];
    NSInteger mIdx = self.segThermalMode.selectedSegmentIndex;
    if (mIdx >= 0 && mIdx < (NSInteger)modes.count) {
        self.config[@"thermalMode"] = modes[mIdx];
    }

    self.config[@"hzEnabled"] = @(self.swHzEnabled.isOn);
    self.config[@"hzScope"] = @(self.segHzScope.selectedSegmentIndex);

    NSArray *targets = @[@(120), @(90), @(80), @(60)];
    NSInteger tIdx = self.segHzTarget.selectedSegmentIndex;
    if (tIdx >= 0 && tIdx < (NSInteger)targets.count) {
        self.config[@"hzTarget"] = targets[tIdx];
    }

    self.config[@"hzLockMin80"] = @(self.swHzLockMin80.isOn);
    self.config[@"hzBypassLPM"] = @(self.swHzBypassLPM.isOn);
    self.config[@"hzBypassThermal"] = @(self.swHzBypassThermal.isOn);
    self.config[@"hzUnlockReplay"] = @(self.swHzUnlockReplay.isOn);

    NSError *err = nil;
    if (![[THConfigManager shared] saveConfig:self.config notifyThermal:nThermal notifyDisplay:nDisplay error:&err]) {
        [self showAlert:@"保存失败" message:err.localizedDescription ?: @"无法写入配置文件"];
    }
}

- (void)onThermalChanged {
    [self persistThermal:YES display:NO];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshTelemetry];
    });
}

- (void)onThermalModeChanged {
    if (!self.swThermalEnabled.isOn) {
        self.swThermalEnabled.on = YES;
    }
    [self persistThermal:YES display:NO];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshTelemetry];
    });
}

- (void)onDisplayChanged {
    [self persistThermal:NO display:YES];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:THSectionDisplay]
                  withRowAnimation:UITableViewRowAnimationNone];
}

- (void)showAlert:(NSString *)title message:(NSString *)msg {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return THSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case THSectionTelemetry: return 3;
        case THSectionThermal:   return 4;
        case THSectionDisplay:   return 8;
        case THSectionActions:   return 1;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case THSectionTelemetry: return @"实时硬件遥测";
        case THSectionThermal:   return @"CPU 温控与频率调度 (Hello CPU)";
        case THSectionDisplay:   return @"120Hz 高刷解锁 (Hello 120Hz)";
        case THSectionActions:   return @"系统操作";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == THSectionThermal) {
        return @"档位支持实时热切换：满血=无视温控，中度=流畅省电甜点区，低频=模拟省电限频(~1400MHz)。首次开关“防降亮度”需在 Dopamine 中重启用户空间。";
    }
    if (section == THSectionDisplay) {
        return @"解除 ProMotion 默认 80Hz 滚动上限。修改后划掉目标 App 后台重开即可生效；更改系统桌面/全局效果建议点击下方注销桌面。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == THSectionTelemetry) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"系统当前温控状态";
            cell.detailTextLabel.text = self.telemetry.thermalStateText ?: @"读取中";
            cell.detailTextLabel.textColor = self.telemetry.thermalStateColor ?: [UIColor labelColor];
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"电池温度 / 实时功率";
            NSString *tempStr = (self.telemetry.batteryTempC > 0) ? [NSString stringWithFormat:@"%.1f°C", self.telemetry.batteryTempC] : @"--";
            NSString *pwrStr = (fabs(self.telemetry.instantPowerW) > 0.01) ? [NSString stringWithFormat:@"%+.2fW", self.telemetry.instantPowerW] : @"--";
            NSString *capStr = (self.telemetry.batteryPercent >= 0) ? [NSString stringWithFormat:@"%ld%%", (long)self.telemetry.batteryPercent] : @"";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@", tempStr, pwrStr, capStr];
        } else {
            cell.textLabel.text = @"本机型号 / 屏幕上限";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %ld Hz", self.telemetry.deviceMachine ?: @"iPhone", (long)self.telemetry.maxScreenFPS];
        }
        return cell;
    }

    if (indexPath.section == THSectionThermal) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"启用温控调度";
            cell.accessoryView = self.swThermalEnabled;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"运行档位";
            cell.accessoryView = self.segThermalMode;
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"拦截传感器升温（解除温控）";
            cell.accessoryView = self.swThermalBypass;
        } else {
            cell.textLabel.text = @"锁定背光表（防发热暗屏）";
            cell.accessoryView = self.swAntiDimming;
        }
        return cell;
    }

    if (indexPath.section == THSectionDisplay) {
        if (indexPath.row == 7) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.textLabel.text = @"配置白名单应用";
            NSDictionary *apps = [self.config[@"hzApps"] isKindOfClass:[NSDictionary class]] ? self.config[@"hzApps"] : @{};
            cell.detailTextLabel.text = [NSString stringWithFormat:@"已选 %lu 个", (unsigned long)apps.count];
            return cell;
        }
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        switch (indexPath.row) {
            case 0: cell.textLabel.text = @"启用 120Hz 高刷解锁"; cell.accessoryView = self.swHzEnabled; break;
            case 1: cell.textLabel.text = @"生效范围"; cell.accessoryView = self.segHzScope; break;
            case 2: cell.textLabel.text = @"目标最高刷新率 (Hz)"; cell.accessoryView = self.segHzTarget; break;
            case 3: cell.textLabel.text = @"强锁最低 80Hz（极速跟手）"; cell.accessoryView = self.swHzLockMin80; break;
            case 4: cell.textLabel.text = @"低电量模式下保持高刷"; cell.accessoryView = self.swHzBypassLPM; break;
            case 5: cell.textLabel.text = @"屏蔽应用层发热降帧"; cell.accessoryView = self.swHzBypassThermal; break;
            case 6: cell.textLabel.text = @"录屏防掉帧 (replayd)"; cell.accessoryView = self.swHzUnlockReplay; break;
        }
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.textLabel.text = @"注销桌面 (Respring) 使界面与高刷设置生效";
    cell.textLabel.textColor = [UIColor systemBlueColor];
    cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == THSectionDisplay && indexPath.row == 7) {
        THAppPickerViewController *vc = [[THAppPickerViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:vc animated:YES];
    } else if (indexPath.section == THSectionActions && indexPath.row == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"注销桌面 (Respring)？"
                                                                       message:@"将重启 SpringBoard 以刷新 120Hz 桌面及全局高刷设置。若修改了防降亮度开关，请前往 Dopamine 重启用户空间。"
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"立即注销" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            if (![[THConfigManager shared] respring]) {
                [self showAlert:@"提示" message:@"未能调用 sbreload，请手动在 Dopamine 中注销桌面。"];
            }
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end
