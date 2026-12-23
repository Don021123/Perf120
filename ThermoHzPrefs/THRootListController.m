#import "THRootListController.h"
#import "THMainTableController.h"

@interface THRootListController ()
@property (nonatomic, strong) THMainTableController *tableVC;
@end

@implementation THRootListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"ThermoHz";

    self.tableVC = [[THMainTableController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [self addChildViewController:self.tableVC];
    self.tableVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableVC.view];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.tableVC.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableVC.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];

    [self.tableVC didMoveToParentViewController:self];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                           target:self.tableVC
                                                                                           action:@selector(refreshTelemetry)];
}

@end
