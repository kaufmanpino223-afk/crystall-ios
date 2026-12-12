#import <WebKit/WebKit.h>
#import <ImageIO/ImageIO.h>
#import <PhotosUI/PhotosUI.h>
#import <QuickLook/QuickLook.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "CrystallControllerNav.h"
#import "CrystallLoadingView.h"
#import "CrystallQuickInstall.h"
#import "CrystallFocusStyle.h"
#import "CrystallBackdrop.h"
#import "CrystallShortcuts.h"
#import "authenticator/BaseAuthenticator.h"
#import "config.h"
#import "installer/FabricInstallViewController.h"
#import "installer/ForgeInstallViewController.h"
#import "installer/ModpackInstallViewController.h"
#import "AccountAvatar.h"
#import "FolderBrowserViewController.h"
#import "LauncherMenuViewController.h"
#import "LauncherNavigationController.h"
#import "LauncherNewsViewController.h"
#import "LauncherPreferences.h"
#import "LauncherProfileEditorViewController.h"
#import "PLProfiles.h"
#import "UIKit+hook.h"
#import "utils.h"

// Rows of the sidebar, in the order LauncherMenuViewController adds them
enum {
    CrystallSidebarRowBrowse = 1,
    CrystallSidebarRowProfiles = 2,
    CrystallSidebarRowSettings = 3
};

// WKUserContentController keeps its handlers alive; go through a weak link to avoid a cycle.
@interface CrystallWeakScriptHandler : NSObject<WKScriptMessageHandler>
@property(nonatomic, weak) id<WKScriptMessageHandler> target;
@end

@implementation CrystallWeakScriptHandler
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    [self.target userContentController:controller didReceiveScriptMessage:message];
}
@end

@interface LauncherNewsViewController()<WKNavigationDelegate, WKScriptMessageHandler, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, QLPreviewControllerDataSource>
@property(nonatomic) WKWebView *webView;
@property(nonatomic) CAGradientLayer *bottomFade;
@property(nonatomic) BOOL triedDataAccess;
@property(nonatomic) BOOL pageReady;
@property(nonatomic) NSArray<NSURL *> *shotURLs;
@property(nonatomic) NSString *avatarURL, *avatarKey;
@end

@implementation LauncherNewsViewController

- (id)init {
    self = [super init];
    self.title = localize(@"Home", nil);
    return self;
}

- (NSString *)imageName {
    return @"MenuHome";
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    WKWebViewConfiguration *webConfig = [[WKWebViewConfiguration alloc] init];
    CrystallWeakScriptHandler *handler = [CrystallWeakScriptHandler new];
    handler.target = self;
    [webConfig.userContentController addScriptMessageHandler:handler name:@"crystall"];
    // A video background plays by itself, muted and inline
    webConfig.allowsInlineMediaPlayback = YES;
    webConfig.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;

    self.webView = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:webConfig];
    self.webView.translatesAutoresizingMaskIntoConstraints = NO;
    self.webView.navigationDelegate = self;
    self.webView.opaque = NO;
    self.webView.backgroundColor = UIColor.clearColor;
    self.webView.scrollView.backgroundColor = UIColor.clearColor;
    // Let UIKit inset the content for the navigation bar and the bottom toolbar
    self.webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
    self.webView.scrollView.showsHorizontalScrollIndicator = NO;
    self.webView.scrollView.alwaysBounceHorizontal = NO;
    [self.view addSubview:self.webView];
    // The Play bar floats over the page: fade the page out under it so the two never mix
    self.bottomFade = [CAGradientLayer layer];
    [self.view.layer addSublayer:self.bottomFade];
    // Keep the page out from under the sidebar (iOS 26 extends content beneath it)
    [NSLayoutConstraint activateConstraints:@[
        [self.webView.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [self.webView.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [self.webView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.webView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    // Built-in page, works offline. Its texts are in German and English.
    [self loadHomePageWithDataAccess:YES];

    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(setNeedsHomeRefresh)
        name:CrystallHomeNeedsRefreshNotification
        object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(setNeedsHomeRefresh)
        name:CrystallFocusStyleChangedNotification
        object:nil];

    if(!isJailbroken && getPrefBool(@"warnings.limited_ram_warn") && (roundf(NSProcessInfo.processInfo.physicalMemory / 0x1000000) < 3900)) {
        // "This device has a limited amount of memory available."
        [self showWarningAlert:@"limited_ram" hasPreference:YES exitWhenCompleted:NO];
    }

    self.navigationItem.leftBarButtonItem = self.splitViewController.displayModeButtonItem;
    self.navigationItem.rightBarButtonItem = [sidebarViewController drawAccountButton];
    self.navigationItem.leftItemsSupplementBackButton = true;
}

// The page needs read access to the bundle and, for a picked Home background, to the data folder.
// WebKit only opens the page when the page itself lies inside the folder it may read, so the
// shared folder is worked out from the page's own path, spelled exactly as WebKit will see it.
- (void)loadHomePageWithDataAccess:(BOOL)dataAccess {
    NSURL *homeURL = [NSBundle.mainBundle URLForResource:@"home" withExtension:@"html"];
    if (!homeURL) return;
    self.triedDataAccess = dataAccess;
    NSURL *readable = NSBundle.mainBundle.bundleURL;
    const char *home = getenv("AME_HOME");
    if (dataAccess && home) {
        NSArray *pageParts = homeURL.path.pathComponents;
        NSArray *dataParts = [NSString stringWithUTF8String:home].pathComponents;
        NSUInteger shared = 0;
        while (shared < pageParts.count && shared < dataParts.count && [pageParts[shared] isEqualToString:dataParts[shared]]) shared++;
        if (shared > 2) {
            NSString *folder = [NSString pathWithComponents:[pageParts subarrayWithRange:NSMakeRange(0, shared)]];
            if ([homeURL.path hasPrefix:[folder stringByAppendingString:@"/"]]) {
                readable = [NSURL fileURLWithPath:folder isDirectory:YES];
            }
        }
    }
    self.pageReady = NO;
    [self.webView loadFileURL:homeURL allowingReadAccessToURL:readable];
    if (dataAccess) {
        // Should the page stay empty anyway, open it the way it always worked
        __weak LauncherNewsViewController *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakSelf && !weakSelf.pageReady && weakSelf.triedDataAccess) {
                NSLog(@"[Home] Page did not report in, loading it without data folder access");
                [weakSelf loadHomePageWithDataAccess:NO];
            }
        });
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutBottomFade];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self layoutBottomFade];
}

- (void)layoutBottomFade {
    CGFloat inset = self.view.safeAreaInsets.bottom;
    CGFloat height = inset > 0 ? inset + 24 : 0;
    UIColor *base = [UIColor.systemGroupedBackgroundColor resolvedColorWithTraitCollection:self.traitCollection];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.bottomFade.frame = CGRectMake(0, CGRectGetHeight(self.view.bounds) - height, CGRectGetWidth(self.view.bounds), height);
    self.bottomFade.colors = @[(id)[base colorWithAlphaComponent:0].CGColor, (id)[base colorWithAlphaComponent:0.82].CGColor, (id)base.CGColor];
    self.bottomFade.locations = @[@0, @0.45, @1];
    [CATransaction commit];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.navigationItem.rightBarButtonItem = [sidebarViewController drawAccountButton];
    // Pick up changes made in the profile editor or installers; this also refreshes the page
    LauncherNavigationController *nav = (LauncherNavigationController *)self.navigationController;
    if ([nav respondsToSelector:@selector(reloadProfileList)]) {
        [nav reloadProfileList];
    }
    [self setNeedsHomeRefresh];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

#pragma mark - Live data for the page

- (void)setNeedsHomeRefresh {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(pushHomeData) object:nil];
    [self performSelector:@selector(pushHomeData) withObject:nil afterDelay:0.15];
}

- (NSInteger)installedVersionCount {
    NSString *versionsPath = [NSString stringWithFormat:@"%s/versions", getenv("GAME_DIR")];
    NSInteger count = 0;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:versionsPath error:nil]) {
        BOOL isDirectory = NO;
        NSString *path = [versionsPath stringByAppendingPathComponent:name];
        if ([NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isDirectory] && isDirectory) {
            count++;
        }
    }
    return count;
}

- (NSString *)defaultProfileIcon {
    // Drawn again when the crystal colour (Settings > General) changes
    static NSString *icon, *iconStyle;
    NSString *style = [getPrefObject(@"general.loading_style") description] ?: @"";
    if (!icon || ![iconStyle isEqualToString:style]) {
        iconStyle = style;
        UIImage *image = CrystallCrystalIcon(64);
        NSData *png = image ? UIImagePNGRepresentation(image) : nil;
        icon = png ? [@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]] : @"";
    }
    return icon;
}

- (NSDictionary *)homeData {
    NSMutableDictionary *data = [NSMutableDictionary new];
    data[@"lang"] = currentLanguageCode();
    NSString *model = UIDevice.currentDevice.model;
    data[@"device"] = [model hasPrefix:@"iPad"] ? @"iPad" : ([model hasPrefix:@"iPhone"] ? @"iPhone" : model);

    NSString *profileName = PLProfiles.current.selectedProfileName;
    NSDictionary *profile = PLProfiles.current.selectedProfile;
    if (profile) {
        NSMutableDictionary *p = [NSMutableDictionary new];
        p[@"name"] = profile[@"name"] ?: profileName ?: @"";
        p[@"version"] = profile[@"lastVersionId"] ?: @"";
        NSString *icon = profile[@"icon"];
        p[@"icon"] = ([icon isKindOfClass:NSString.class] && [icon hasPrefix:@"data:image"]) ? icon : [self defaultProfileIcon];
        NSNumber *lastPlayed = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"crystall.lastPlayed"][profileName];
        if ([lastPlayed isKindOfClass:NSNumber.class]) {
            p[@"lastPlayed"] = @(lastPlayed.doubleValue * 1000.0);
        }
        NSNumber *playTime = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"crystall.playTime"][profileName];
        p[@"playTime"] = [playTime isKindOfClass:NSNumber.class] ? playTime : @0;
        data[@"profile"] = p;
    }

    // All profiles for the quick switch row, most recently played first
    NSMutableArray *list = [NSMutableArray new];
    NSDictionary *playedAll = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"crystall.lastPlayed"];
    NSDictionary *allProfiles = PLProfiles.current.profiles;
    for (NSString *key in allProfiles) {
        NSDictionary *item = allProfiles[key];
        if (![key isKindOfClass:NSString.class] || ![item isKindOfClass:NSDictionary.class]) continue;
        NSString *name = item[@"name"], *version = item[@"lastVersionId"], *icon = item[@"icon"];
        NSNumber *played = playedAll[key];
        [list addObject:@{
            @"key": key,
            @"name": ([name isKindOfClass:NSString.class] && name.length) ? name : key,
            @"version": [version isKindOfClass:NSString.class] ? version : @"",
            @"icon": ([icon isKindOfClass:NSString.class] && [icon hasPrefix:@"data:image"]) ? icon : [self defaultProfileIcon],
            @"selected": @([key isEqualToString:profileName]),
            @"played": [played isKindOfClass:NSNumber.class] ? played : @0
        }];
    }
    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult order = [b[@"played"] compare:a[@"played"]];
        return order != NSOrderedSame ? order : [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    data[@"profiles"] = list;

    // Mods in the selected profile's game folder
    NSString *gameDir = [NSString stringWithFormat:@"%s/instances/%@/%@", getenv("AME_HOME"),
        getPrefObject(@"general.game_directory"), [PLProfiles resolveKeyForCurrentProfile:@"gameDir"]].stringByStandardizingPath;
    NSInteger mods = 0;
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[gameDir stringByAppendingPathComponent:@"mods"] error:nil]) {
        if ([file.pathExtension.lowercaseString isEqualToString:@"jar"]) mods++;
    }
    data[@"mods"] = @(mods);

    // The newest screenshots of this profile
    NSArray<NSURL *> *shots = [self screenshotURLs];
    NSMutableArray *shotList = [NSMutableArray new];
    for (NSURL *shot in shots) {
        if (shotList.count >= 8) break;
        NSString *thumb = [self thumbnailFor:shot];
        if (thumb) [shotList addObject:@{@"name": shot.lastPathComponent, @"thumb": thumb}];
    }
    data[@"shots"] = shotList;

    // One-tap installs (Fabric API, Sodium, Iris, ...) for this profile
    __weak LauncherNewsViewController *weakHome = self;
    CrystallQuickInstall.changed = ^{ [weakHome setNeedsHomeRefresh]; };
    data[@"quick"] = [CrystallQuickInstall stateForSelectedProfile];
    data[@"shotCount"] = @(shots.count);

    // The signed-in account
    NSDictionary *auth = BaseAuthenticator.current.authData;
    NSString *user = auth[@"username"];
    if ([user isKindOfClass:NSString.class] && user.length) {
        BOOL demo = [user hasPrefix:@"Demo."];
        NSString *shown = demo ? [user substringFromIndex:5] : user;
        NSString *gamertag = auth[@"xboxGamertag"];
        NSMutableDictionary *account = [NSMutableDictionary new];
        account[@"name"] = shown;
        account[@"kind"] = demo ? @"demo" : ([gamertag isKindOfClass:NSString.class] ? @"microsoft" : @"local");
        if ([gamertag isKindOfClass:NSString.class] && [gamertag caseInsensitiveCompare:shown] != NSOrderedSame) {
            account[@"gamertag"] = gamertag;
        }
        // The face of the player's skin (also for local accounts named like a real player);
        // the page shows a plain face until it is loaded, or when there is none
        [self loadAvatarFor:auth];
        if (self.avatarURL) account[@"avatar"] = self.avatarURL;
        data[@"account"] = account;
    }

    NSDictionary *background = [self backgroundForPage];
    data[@"background"] = background ?: (id)NSNull.null;
    id crystal = getPrefObject(@"general.loading_style");
    data[@"crystal"] = [crystal isKindOfClass:NSString.class] ? crystal : @"white";
    data[@"pad"] = @(CrystallControllerNav.isActive);
    data[@"focus"] = [CrystallFocusStyle webStyle];
    data[@"renderer"] = [PLProfiles resolveKeyForCurrentProfile:@"renderer"] ?: @"auto";
    data[@"memory"] = @{
        @"allocated": @(getPrefInt(@"java.allocated_memory")),
        @"total": @(NSProcessInfo.processInfo.physicalMemory / 1048576)
    };
    data[@"jit"] = @(isJITEnabled(false));
    data[@"counts"] = @{
        @"versions": @([self installedVersionCount]),
        @"profiles": @(PLProfiles.current.profiles.count)
    };
    id latest = getPrefObject(@"internal.latest_version");
    if ([latest isKindOfClass:NSDictionary.class]) {
        data[@"latest"] = latest;
    }
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"";
#ifdef CONFIG_COMMIT
    data[@"build"] = [NSString stringWithFormat:@"%@ · %s", version, CONFIG_COMMIT];
#else
    data[@"build"] = version;
#endif
    return data;
}

#pragma mark - Player face

- (void)loadAvatarFor:(NSDictionary *)auth {
    NSString *key = [NSString stringWithFormat:@"%@|%@", auth[@"username"], auth[@"profileId"]];
    if ([key isEqualToString:self.avatarKey]) return;
    self.avatarKey = key;
    self.avatarURL = nil;
    __weak LauncherNewsViewController *weakSelf = self;
    loadAccountAvatar(auth, 64, ^(UIImage *face) {
        LauncherNewsViewController *me = weakSelf;
        if (!me || ![me.avatarKey isEqualToString:key]) return;
        NSData *png = face ? UIImagePNGRepresentation(face) : nil;
        NSString *url = png ? [@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]] : nil;
        if ((url == nil && me.avatarURL == nil) || [url isEqualToString:me.avatarURL]) return;
        me.avatarURL = url;
        [me setNeedsHomeRefresh];
    });
}

#pragma mark - Screenshots

// The selected profile's screenshots, newest first
- (NSArray<NSURL *> *)screenshotURLs {
    NSString *gameDir = [NSString stringWithFormat:@"%s/instances/%@/%@", getenv("AME_HOME"),
        getPrefObject(@"general.game_directory"), [PLProfiles resolveKeyForCurrentProfile:@"gameDir"]].stringByStandardizingPath;
    NSURL *folder = [NSURL fileURLWithPath:[gameDir stringByAppendingPathComponent:@"screenshots"]];
    NSArray<NSURL *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folder
        includingPropertiesForKeys:@[NSURLContentModificationDateKey] options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    NSMutableArray<NSURL *> *images = [NSMutableArray new];
    for (NSURL *file in files) {
        NSString *ext = file.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) [images addObject:file];
    }
    [images sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        NSDate *da = nil, *db = nil;
        [a getResourceValue:&da forKey:NSURLContentModificationDateKey error:nil];
        [b getResourceValue:&db forKey:NSURLContentModificationDateKey error:nil];
        NSDate *newer = db ?: NSDate.distantPast, *older = da ?: NSDate.distantPast;
        return [newer compare:older];
    }];
    return images;
}

// A small JPEG for the Home page, made once per file and kept while the app runs
- (NSString *)thumbnailFor:(NSURL *)file {
    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSDate *modified = nil;
    [file getResourceValue:&modified forKey:NSURLContentModificationDateKey error:nil];
    NSString *key = [NSString stringWithFormat:@"%@|%f", file.path, modified.timeIntervalSince1970];
    NSString *cached = [cache objectForKey:key];
    if (cached) return cached;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)file, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @420
    };
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumb) return nil;
    NSData *jpeg = UIImageJPEGRepresentation([UIImage imageWithCGImage:thumb], 0.72);
    CGImageRelease(thumb);
    if (!jpeg) return nil;
    NSString *url = [@"data:image/jpeg;base64," stringByAppendingString:[jpeg base64EncodedStringWithOptions:0]];
    [cache setObject:url forKey:key];
    return url;
}

- (void)openScreenshotNamed:(NSString *)name {
    NSArray<NSURL *> *all = [self screenshotURLs];
    NSUInteger index = [all indexOfObjectPassingTest:^BOOL(NSURL *url, NSUInteger i, BOOL *stop) {
        return [url.lastPathComponent isEqualToString:name];
    }];
    if (index == NSNotFound) return;
    self.shotURLs = all;
    QLPreviewController *preview = [QLPreviewController new];
    preview.dataSource = self;
    preview.currentPreviewItemIndex = index;
    [self presentViewController:preview animated:YES completion:nil];
}

- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)controller {
    return self.shotURLs.count;
}

- (id<QLPreviewItem>)previewController:(QLPreviewController *)controller previewItemAtIndex:(NSInteger)index {
    return self.shotURLs[index];
}

- (void)pushHomeData {
    if (!self.pageReady || !self.isViewLoaded) return;
    NSMutableDictionary *data = [self homeData].mutableCopy;
    if (![NSJSONSerialization isValidJSONObject:data]) {
        // Something odd came from the prefs; never let that crash the launcher
        [data removeObjectForKey:@"latest"];
        if (![NSJSONSerialization isValidJSONObject:data]) return;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:data options:0 error:nil];
    if (!json) return;
    NSString *script = [NSString stringWithFormat:@"window.Crystall && window.Crystall.update(%@);",
        [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
    [self.webView evaluateJavaScript:script completionHandler:nil];
}

#pragma mark - Buttons on the page

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *body = message.body;
    NSString *action = body[@"action"];
    if (![action isKindOfClass:NSString.class]) return;
    LauncherNavigationController *nav = (LauncherNavigationController *)self.navigationController;

    if ([action isEqualToString:@"ready"]) {
        self.pageReady = YES;
        [self pushHomeData];
    } else if ([action isEqualToString:@"play"]) {
        [nav playFromHome];
    } else if ([action isEqualToString:@"switchProfile"]) {
        [self showProfilePickerFromRect:[self rectFromMessage:body]];
    } else if ([action isEqualToString:@"newProfile"]) {
        [self showNewProfileMenuFromRect:[self rectFromMessage:body]];
    } else if ([action isEqualToString:@"installMod"]) {
        [self openSidebarRow:CrystallSidebarRowBrowse];
    } else if ([action isEqualToString:@"controls"]) {
        [nav enterCustomControls];
    } else if ([action isEqualToString:@"profiles"]) {
        [self openSidebarRow:CrystallSidebarRowProfiles];
    } else if ([action isEqualToString:@"settings"]) {
        [self openSidebarRow:CrystallSidebarRowSettings];
    } else if ([action isEqualToString:@"selectProfile"]) {
        NSString *key = body[@"key"];
        if ([key isKindOfClass:NSString.class] && PLProfiles.current.profiles[key]) {
            [nav selectProfileNamed:key];
        }
    } else if ([action isEqualToString:@"account"]) {
        LauncherMenuViewController *menu = sidebarViewController;
        if (menu.accountButton) {
            [menu selectAccount:menu.accountButton];
        }
    } else if ([action isEqualToString:@"background"]) {
        [self showBackgroundMenuFromRect:[self rectFromMessage:body]];
    } else if ([action isEqualToString:@"quickInstall"]) {
        NSString *slug = body[@"key"];
        if ([slug isKindOfClass:NSString.class]) [CrystallQuickInstall install:slug];
    } else if ([action isEqualToString:@"installFabric"]) {
        [self presentNavigatedViewController:[FabricInstallViewController new]];
    } else if ([action isEqualToString:@"screenshot"]) {
        NSString *name = body[@"key"];
        if ([name isKindOfClass:NSString.class]) [self openScreenshotNamed:name];
    } else if ([action isEqualToString:@"screenshots"]) {
        NSURL *first = [self screenshotURLs].firstObject;
        if (first) [FolderBrowserViewController presentForPath:first.URLByDeletingLastPathComponent.path];
    } else if ([action isEqualToString:@"runJar"]) {
        [nav enterModInstaller];
    } else if ([action isEqualToString:@"sendLogs"]) {
        NSURL *log = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%s/latestlog.old.txt", getenv("AME_HOME")]];
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[log] applicationActivities:nil];
        share.popoverPresentationController.sourceView = self.webView;
        share.popoverPresentationController.sourceRect = [self rectFromMessage:body];
        [self presentViewController:share animated:YES completion:nil];
    }
}

// The page sends document coordinates; turn them into a rect in the web view.
- (CGRect)rectFromMessage:(NSDictionary *)body {
    UIScrollView *scrollView = self.webView.scrollView;
    CGFloat zoom = scrollView.zoomScale > 0 ? scrollView.zoomScale : 1;
    CGRect rect = CGRectMake([body[@"x"] doubleValue] * zoom - scrollView.contentOffset.x,
                             [body[@"y"] doubleValue] * zoom - scrollView.contentOffset.y,
                             MAX(1, [body[@"w"] doubleValue] * zoom),
                             MAX(1, [body[@"h"] doubleValue] * zoom));
    return CGRectIntersectsRect(rect, self.webView.bounds) ? rect : CGRectMake(CGRectGetMidX(self.webView.bounds), CGRectGetMidY(self.webView.bounds), 1, 1);
}

- (void)openSidebarRow:(NSInteger)row {
    LauncherMenuViewController *menu = sidebarViewController;
    if (row >= [menu tableView:menu.tableView numberOfRowsInSection:0]) return;
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:row inSection:0];
    [menu.tableView selectRowAtIndexPath:indexPath animated:NO scrollPosition:UITableViewScrollPositionNone];
    [menu tableView:menu.tableView didSelectRowAtIndexPath:indexPath];
}

- (void)presentSheet:(UIAlertController *)sheet fromRect:(CGRect)rect {
    sheet.popoverPresentationController.sourceView = self.webView;
    sheet.popoverPresentationController.sourceRect = rect;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showProfilePickerFromRect:(CGRect)rect {
    NSDictionary *profiles = PLProfiles.current.profiles;
    if (profiles.count == 0) {
        [self openSidebarRow:CrystallSidebarRowProfiles];
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:localize(@"Profiles", nil)
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSString *selected = PLProfiles.current.selectedProfileName;
    for (NSString *key in profiles.allKeys) {
        NSString *title = profiles[key][@"name"] ?: key;
        if ([key isEqualToString:selected]) {
            title = [NSString stringWithFormat:@"✓ %@", title];
        }
        __weak LauncherNewsViewController *weakSelf = self;
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [(LauncherNavigationController *)weakSelf.navigationController selectProfileNamed:key];
        }]];
    }
    if (selected && profiles[selected]) {
        __weak LauncherNewsViewController *weakSelf = self;
        [sheet addAction:[UIAlertAction actionWithTitle:localize(@"crystall.shortcut.add", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [CrystallShortcuts addToHomeScreen:selected from:weakSelf sourceView:nil];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:sheet fromRect:rect];
}

- (void)presentNavigatedViewController:(UIViewController *)vc {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self presentViewController:nav animated:YES completion:nil];
}

// Same choices as the + button on the Profiles page
- (void)showNewProfileMenuFromRect:(CGRect)rect {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:localize(@"profile.title.create", nil)
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak LauncherNewsViewController *weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Vanilla" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        LauncherProfileEditorViewController *vc = [LauncherProfileEditorViewController new];
        vc.profile = @{@"name": @"", @"lastVersionId": @"latest-release"}.mutableCopy;
        [weakSelf presentNavigatedViewController:vc];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Fabric/Quilt" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weakSelf presentNavigatedViewController:[FabricInstallViewController new]];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Forge" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weakSelf presentNavigatedViewController:[ForgeInstallViewController new]];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Modpack" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weakSelf presentNavigatedViewController:[ModpackInstallViewController new]];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:sheet fromRect:rect];
}

#pragma mark - Home background (a picture, GIF or video from the device, or a link)

// Stored as {kind: image|video, file: name in AME_HOME/crystall} or {kind, url: http(s) link}
static NSString *const CrystallBackgroundKey = @"crystall.homeBackground";

- (NSString *)backgroundFolder {
    return [NSString stringWithFormat:@"%s/crystall", getenv("AME_HOME")];
}

- (NSDictionary *)backgroundForPage {
    NSString *live = CrystallBackdrop.liveWallpaper;
    if (live) return @{@"kind": @"live", @"url": live};
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:CrystallBackgroundKey];
    NSString *kind = saved[@"kind"];
    if (![kind isKindOfClass:NSString.class]) return nil;
    NSString *file = saved[@"file"], *link = saved[@"url"];
    if ([file isKindOfClass:NSString.class]) {
        NSString *path = [self.backgroundFolder stringByAppendingPathComponent:file.lastPathComponent];
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        if (!attributes) return nil;
        // The change date makes the page load a new pick even when the file name stays the same
        NSURLComponents *url = [NSURLComponents componentsWithURL:[NSURL fileURLWithPath:path] resolvingAgainstBaseURL:NO];
        url.query = [NSString stringWithFormat:@"v=%.0f", attributes.fileModificationDate.timeIntervalSince1970];
        return @{@"kind": kind, @"url": url.URL.absoluteString ?: @""};
    }
    if ([link isKindOfClass:NSString.class]) {
        return @{@"kind": kind, @"url": link};
    }
    return nil;
}

- (void)saveBackground:(NSDictionary *)background {
    // A picture of one's own (or going back to the End scene) replaces the live wallpaper
    setPrefObject(@"general.wallpaper", @"none");
    if (background) {
        [NSUserDefaults.standardUserDefaults setObject:background forKey:CrystallBackgroundKey];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:CrystallBackgroundKey];
    }
    // Only one picked file is kept
    NSString *keep = [background[@"file"] isKindOfClass:NSString.class] ? background[@"file"] : nil;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:self.backgroundFolder error:nil]) {
        if ([name hasPrefix:@"background"] && ![name isEqualToString:keep]) {
            [NSFileManager.defaultManager removeItemAtPath:[self.backgroundFolder stringByAppendingPathComponent:name] error:nil];
        }
    }
    [NSNotificationCenter.defaultCenter postNotificationName:CrystallBackdropChangedNotification object:nil];
    [self setNeedsHomeRefresh];
}

// Copies a picked file into the data folder and makes it the background
- (BOOL)useBackgroundFile:(NSURL *)source kind:(NSString *)kind {
    NSString *extension = source.pathExtension.lowercaseString;
    if (extension.length == 0) extension = [kind isEqualToString:@"video"] ? @"mp4" : @"jpg";
    NSString *name = [NSString stringWithFormat:@"background-%.0f.%@", NSDate.date.timeIntervalSince1970, extension];
    [NSFileManager.defaultManager createDirectoryAtPath:self.backgroundFolder withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *target = [self.backgroundFolder stringByAppendingPathComponent:name];
    if (![NSFileManager.defaultManager copyItemAtPath:source.path toPath:target error:nil]) {
        return NO;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self saveBackground:@{@"kind": kind, @"file": name}];
    });
    return YES;
}

- (void)showBackgroundFailed {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"crystall.background.failed", nil)
            message:nil preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)showBackgroundMenuFromRect:(CGRect)rect {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:localize(@"crystall.background", nil)
        message:localize(@"crystall.background.message", nil) preferredStyle:UIAlertControllerStyleActionSheet];
    __weak LauncherNewsViewController *weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"crystall.background.photos", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        config.filter = [PHPickerFilter anyFilterMatchingSubfilters:@[PHPickerFilter.imagesFilter, PHPickerFilter.videosFilter]];
        config.selectionLimit = 1;
        config.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCompatible;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        picker.delegate = weakSelf;
        [weakSelf presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"crystall.background.files", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeImage, UTTypeMovie] asCopy:YES];
        picker.delegate = weakSelf;
        [weakSelf presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"crystall.background.link", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weakSelf askForBackgroundLink];
    }]];
    if ([[NSUserDefaults.standardUserDefaults dictionaryForKey:CrystallBackgroundKey][@"kind"] isEqual:@"video"]) {
        BOOL muted = [NSUserDefaults.standardUserDefaults boolForKey:CrystallBackdropMutedKey];
        [sheet addAction:[UIAlertAction actionWithTitle:localize(muted ? @"crystall.background.sound_on" : @"crystall.background.sound_off", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [NSUserDefaults.standardUserDefaults setBool:!muted forKey:CrystallBackdropMutedKey];
            [NSNotificationCenter.defaultCenter postNotificationName:CrystallBackdropChangedNotification object:nil];
        }]];
    }
    if ([NSUserDefaults.standardUserDefaults dictionaryForKey:CrystallBackgroundKey] || CrystallBackdrop.liveWallpaper) {
        [sheet addAction:[UIAlertAction actionWithTitle:localize(@"crystall.background.reset", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [weakSelf saveBackground:nil];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:sheet fromRect:rect];
}

- (void)askForBackgroundLink {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"crystall.background.link", nil)
        message:localize(@"crystall.background.link.message", nil) preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"https://";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        NSString *old = [NSUserDefaults.standardUserDefaults dictionaryForKey:CrystallBackgroundKey][@"url"];
        if ([old isKindOfClass:NSString.class]) field.text = old;
    }];
    __weak LauncherNewsViewController *weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSURL *url = [NSURL URLWithString:text];
        NSString *scheme = url.scheme.lowercaseString;
        if (!url.host || !([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])) {
            [weakSelf showBackgroundFailed];
            return;
        }
        NSSet *videoTypes = [NSSet setWithArray:@[@"mp4", @"m4v", @"mov", @"webm"]];
        NSString *kind = [videoTypes containsObject:url.pathExtension.lowercaseString] ? @"video" : @"image";
        [weakSelf saveBackground:@{@"kind": kind, @"url": url.absoluteString}];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider *provider = results.firstObject.itemProvider;
    if (!provider) return;
    __weak LauncherNewsViewController *weakSelf = self;
    // GIFs stay GIFs (so they move), videos stay videos, any other picture becomes a JPEG the page can show
    if ([provider hasItemConformingToTypeIdentifier:UTTypeGIF.identifier]) {
        [provider loadFileRepresentationForTypeIdentifier:UTTypeGIF.identifier completionHandler:^(NSURL *url, NSError *error) {
            if (!url || ![weakSelf useBackgroundFile:url kind:@"image"]) [weakSelf showBackgroundFailed];
        }];
    } else if ([provider hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) {
        [provider loadFileRepresentationForTypeIdentifier:UTTypeMovie.identifier completionHandler:^(NSURL *url, NSError *error) {
            if (!url || ![weakSelf useBackgroundFile:url kind:@"video"]) [weakSelf showBackgroundFailed];
        }];
    } else if ([provider canLoadObjectOfClass:UIImage.class]) {
        [provider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
            NSData *jpeg = [object isKindOfClass:UIImage.class] ? UIImageJPEGRepresentation((UIImage *)object, 0.9) : nil;
            NSURL *temp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"crystall-background.jpg"]];
            if (!jpeg || ![jpeg writeToURL:temp atomically:YES] || ![weakSelf useBackgroundFile:temp kind:@"image"]) {
                [weakSelf showBackgroundFailed];
            }
            [NSFileManager.defaultManager removeItemAtURL:temp error:nil];
        }];
    } else {
        [self showBackgroundFailed];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    UTType *type = [UTType typeWithFilenameExtension:url.pathExtension];
    NSString *kind = [type conformsToType:UTTypeMovie] ? @"video" : @"image";
    if (![self useBackgroundFile:url kind:kind]) [self showBackgroundFailed];
}

#pragma mark - Alerts

-(void)showWarningAlert:(NSString *)key hasPreference:(BOOL)isPreferenced exitWhenCompleted:(BOOL)shouldExit {
    UIAlertController *warning = [UIAlertController
                                      alertControllerWithTitle:localize([NSString stringWithFormat:@"login.warn.title.%@", key], nil)
                                      message:localize([NSString stringWithFormat:@"login.warn.message.%@", key], nil)
                                      preferredStyle:UIAlertControllerStyleAlert];

    UIAlertAction *action;
    if(isPreferenced) {
        action = [UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction * action) {
            setPrefBool([NSString stringWithFormat:@"warnings.%@_warn", key], NO);
        }];
    } else if(shouldExit) {
        action = [UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction * action) {
            [UIApplication.sharedApplication performSelector:@selector(suspend)];
            usleep(100*1000);
            exit(0);
        }];
    } else {
        action = [UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleCancel handler:nil];
    }
    warning.popoverPresentationController.sourceView = self.view;
    warning.popoverPresentationController.sourceRect = self.view.bounds;
    [warning addAction:action];
    [self presentViewController:warning animated:YES completion:nil];
}

#pragma mark - WKNavigationDelegate

// If the page could not open with access to the data folder, open it the way it always worked
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (self.triedDataAccess) {
        NSLog(@"[Home] Page did not open with data folder access (%@), loading it without", error.localizedDescription);
        [self loadHomePageWithDataAccess:NO];
    }
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    self.pageReady = NO;
    [self loadHomePageWithDataAccess:self.triedDataAccess];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    self.pageReady = YES;
    [self pushHomeData];
}

- (void)webView:(WKWebView *)webView
decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
     if (navigationAction.navigationType == WKNavigationTypeLinkActivated) {
        openLink(self, navigationAction.request.URL);
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    decisionHandler(WKNavigationActionPolicyAllow);
}

@end
