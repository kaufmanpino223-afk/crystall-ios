#import <UIKit/UIKit.h>

NSMutableArray<NSDictionary *> *localVersionList, *remoteVersionList;

@interface LauncherNavigationController : UINavigationController

@property(nonatomic) UIProgressView *progressViewMain, *progressViewSub;
@property(nonatomic) UILabel* progressText;

- (void)enterModInstallerWithPath:(NSString *)path hitEnterAfterWindowShown:(BOOL)hitEnter;
- (void)fetchLocalVersionList;
- (void)reloadProfileList;
- (void)setInteractionEnabled:(BOOL)enable forDownloading:(BOOL)downloading;
- (void)enterCustomControls;
- (void)enterModInstaller;
// Used by the Home page
- (void)playFromHome;
- (void)selectProfileNamed:(NSString *)name;
// Profiles are loaded and nothing is downloading or starting (used by Home Screen shortcuts)
- (BOOL)readyToPlay;

@end
