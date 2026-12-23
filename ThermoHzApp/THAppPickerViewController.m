#import "THAppPickerViewController.h"
#import "THConfigManager.h"

@interface THAppPickerViewController () <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<THAppEntry *> *allApps;
@property (nonatomic, strong) NSArray<THAppEntry *> *filteredApps;
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *config;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *selectedApps;
@property (nonatomic, strong) UISearchController *searchController;
@end

@implementation THAppPickerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"120Hz 白名单应用";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = 58.0;

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"搜索应用名或 Bundle ID";
    self.navigationItem.searchController = self.searchController;
    self.definesPresentationContext = YES;

    self.config = [[THConfigManager shared] loadConfig];
    NSDictionary *saved = [self.config[@"hzApps"] isKindOfClass:[NSDictionary class]] ? self.config[@"hzApps"] : @{};
    self.selectedApps = [saved mutableCopy];

    self.allApps = [[THConfigManager shared] installedUserApps];
    [self sortAndFilter];
}

- (void)sortAndFilter {
    NSString *q = [self.searchController.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    NSMutableArray<THAppEntry *> *out = [NSMutableArray array];
    for (THAppEntry *app in self.allApps) {
        if (q.length > 0) {
            if (![app.displayName.lowercaseString containsString:q] &&
                ![app.bundleID.lowercaseString containsString:q]) {
                continue;
            }
        }
        [out addObject:app];
    }
    [out sortUsingComparator:^NSComparisonResult(THAppEntry *a, THAppEntry *b) {
        BOOL aSel = [self.selectedApps[a.bundleID] boolValue];
        BOOL bSel = [self.selectedApps[b.bundleID] boolValue];
        if (aSel != bSel) return aSel ? NSOrderedAscending : NSOrderedDescending;
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];
    self.filteredApps = out;
    [self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self sortAndFilter];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.filteredApps.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"勾选后，彻底划掉目标 App 后台再重开即按设定的目标刷新率生效。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const kReuse = @"THAppPickCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kReuse];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kReuse];
        cell.imageView.layer.cornerRadius = 8.0;
        cell.imageView.layer.masksToBounds = YES;
    }

    THAppEntry *app = self.filteredApps[indexPath.row];
    BOOL on = [self.selectedApps[app.bundleID] boolValue];
    cell.textLabel.text = app.displayName;
    cell.detailTextLabel.text = app.bundleID;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.accessoryType = on ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;

    if (app.icon) {
        CGSize sz = CGSizeMake(36, 36);
        UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
        [app.icon drawInRect:CGRectMake(0, 0, sz.width, sz.height)];
        cell.imageView.image = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    } else {
        cell.imageView.image = [UIImage systemImageNamed:@"app.dashed"];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    THAppEntry *app = self.filteredApps[indexPath.row];
    BOOL cur = [self.selectedApps[app.bundleID] boolValue];
    if (cur) {
        [self.selectedApps removeObjectForKey:app.bundleID];
    } else {
        self.selectedApps[app.bundleID] = @YES;
    }
    self.config[@"hzApps"] = self.selectedApps;
    [[THConfigManager shared] saveConfig:self.config notifyThermal:NO notifyDisplay:YES error:nil];
    [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
}

@end
