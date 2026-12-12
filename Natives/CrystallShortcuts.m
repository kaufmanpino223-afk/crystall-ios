#import <WebKit/WebKit.h>
#import "CrystallShortcuts.h"
#import "CrystallLoadingView.h"
#import "LauncherNavigationController.h"
#import "LauncherPreferences.h"
#import "PLProfiles.h"
#import "UIKit+hook.h"
#import "utils.h"

// The world a shortcut asked for: the launcher passes it to the game as --quickPlaySingleplayer
static const char *CSQuickPlayEnv = "CRYSTALL_QUICKPLAY";

@interface CrystallIconRenderer : NSObject <WKNavigationDelegate>
@property(nonatomic) WKWebView *web;
@property(nonatomic, copy) NSString *scene;
@property(nonatomic, copy) void (^done)(UIImage *);
@end

@implementation CrystallIconRenderer

// Draws one still frame of a live wallpaper, square, for the icon
- (void)renderScene:(NSString *)scene in:(UIView *)host done:(void (^)(UIImage *))done {
    self.scene = scene;
    self.done = done;
    NSURL *file = [NSBundle.mainBundle URLForResource:@"wallpaper" withExtension:@"html"];
    if (!file) { done(nil); return; }
    NSURLComponents *url = [NSURLComponents componentsWithURL:file resolvingAgainstBaseURL:NO];
    url.query = [NSString stringWithFormat:@"w=%@&icon=1", scene];
    self.web = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 360, 360) configuration:[WKWebViewConfiguration new]];
    self.web.navigationDelegate = self;
    self.web.userInteractionEnabled = NO;
    self.web.alpha = 0.01;
    [host addSubview:self.web];
    [self.web loadFileURL:url.URL allowingReadAccessToURL:file.URLByDeletingLastPathComponent];
    // Never wait forever: without a picture the icon still gets made
    __weak CrystallIconRenderer *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [weakSelf finish:nil]; });
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    __weak CrystallIconRenderer *weakSelf = self;
    // A moment for the scene to build, then one frame read back as a picture
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [webView evaluateJavaScript:@"window.wallpaper && wallpaper.snapshot ? wallpaper.snapshot() : ''" completionHandler:^(id result, NSError *error) {
            UIImage *image = nil;
            if ([result isKindOfClass:NSString.class] && [result hasPrefix:@"data:image/png;base64,"]) {
                NSData *data = [[NSData alloc] initWithBase64EncodedString:[result substringFromIndex:22] options:0];
                image = [UIImage imageWithData:data];
            }
            [weakSelf finish:image];
        }];
    });
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error { [self finish:nil]; }
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error { [self finish:nil]; }

- (void)finish:(UIImage *)image {
    if (!self.done) return;
    void (^done)(UIImage *) = self.done;
    self.done = nil;
    [self.web removeFromSuperview];
    self.web.navigationDelegate = nil;
    self.web = nil;
    done(image);
}

@end

#pragma mark -

static CrystallIconRenderer *activeRenderer;
static NSDictionary *pendingPlay;
static NSTimer *pendingTimer;
static NSString *lastHandled;
static CFTimeInterval lastHandledAt;

@implementation CrystallShortcuts

#pragma mark Making a shortcut

+ (NSString *)gameDirForProfile:(NSDictionary *)profile {
    return [NSString stringWithFormat:@"%s/instances/%@/%@", getenv("AME_HOME"),
        getPrefObject(@"general.game_directory"), [PLProfiles profile:(NSMutableDictionary *)profile resolveKey:@"gameDir"]].stringByStandardizingPath;
}

// Worlds of an instance, most recently played first: {folder, name, icon path}
+ (NSArray<NSDictionary *> *)worldsForProfile:(NSDictionary *)profile {
    NSString *saves = [[self gameDirForProfile:profile] stringByAppendingPathComponent:@"saves"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *worlds = [NSMutableArray new];
    for (NSString *folder in [fm contentsOfDirectoryAtPath:saves error:nil]) {
        NSString *path = [saves stringByAppendingPathComponent:folder];
        NSString *level = [path stringByAppendingPathComponent:@"level.dat"];
        NSDictionary *attributes = [fm attributesOfItemAtPath:level error:nil];
        if (!attributes) continue;
        [worlds addObject:@{@"folder": folder, @"date": attributes.fileModificationDate ?: NSDate.distantPast,
                            @"icon": [path stringByAppendingPathComponent:@"icon.png"]}];
    }
    [worlds sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"date"] compare:a[@"date"]]; }];
    return worlds;
}

+ (void)present:(UIAlertController *)sheet from:(UIViewController *)vc sourceView:(UIView *)view {
    sheet.popoverPresentationController.sourceView = view ?: vc.view;
    sheet.popoverPresentationController.sourceRect = view ? view.bounds : CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
    [vc presentViewController:sheet animated:YES completion:nil];
}

+ (void)addToHomeScreen:(NSString *)profileName from:(UIViewController *)vc sourceView:(UIView *)sourceView {
    NSDictionary *profile = PLProfiles.current.profiles[profileName];
    if (!profile) return;
    NSArray *worlds = [self worldsForProfile:profile];
    if (worlds.count == 0) {
        [self chooseLookFor:profileName world:nil from:vc sourceView:sourceView];
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:localize(@"crystall.shortcut.open", nil)
        message:localize(@"crystall.shortcut.open.message", nil) preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:localize(@"crystall.shortcut.instance", nil), profile[@"name"] ?: profileName]
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self chooseLookFor:profileName world:nil from:vc sourceView:sourceView];
    }]];
    for (NSDictionary *world in [worlds subarrayWithRange:NSMakeRange(0, MIN(worlds.count, (NSUInteger)12))]) {
        [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"🌍 %@", world[@"folder"]] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self chooseLookFor:profileName world:world from:vc sourceView:sourceView];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self present:sheet from:vc sourceView:sourceView];
}

+ (void)chooseLookFor:(NSString *)profileName world:(NSDictionary *)world from:(UIViewController *)vc sourceView:(UIView *)sourceView {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:localize(@"crystall.shortcut.look", nil)
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSString *scene in @[@"overworld", @"aurora", @"nebula", @"silk"]) {
        NSString *title = localize([@"preference.title.wallpaper-" stringByAppendingString:scene], nil);
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self makeShortcutFor:profileName world:world scene:scene from:vc sourceView:sourceView];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self present:sheet from:vc sourceView:sourceView];
}

// The instance's own picture (a link or data: URL), or its world's icon.png
+ (UIImage *)badgeFor:(NSDictionary *)profile world:(NSDictionary *)world {
    UIImage *image = world ? [UIImage imageWithContentsOfFile:world[@"icon"]] : nil;
    if (!image && [profile[@"icon"] isKindOfClass:NSString.class]) {
        NSURL *url = [NSURL URLWithString:profile[@"icon"]];
        if ([url.scheme isEqualToString:@"data"] || url.isFileURL) {
            image = [UIImage imageWithData:[NSData dataWithContentsOfURL:url]];
        }
    }
    return image ?: CrystallCrystalIcon(180);
}

+ (UIImage *)iconWithBackground:(UIImage *)background badge:(UIImage *)badge {
    CGFloat size = 360;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        [UIColor.blackColor setFill];
        CGContextFillRect(c, CGRectMake(0, 0, size, size));
        if (background) [background drawInRect:CGRectMake(0, 0, size, size)];
        if (!badge) return;
        CGFloat b = size * 0.5;
        CGRect box = CGRectMake((size - b) / 2, (size - b) / 2, b, b);
        UIBezierPath *round = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:b * 0.2];
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeMake(0, 6), 18, [UIColor colorWithWhite:0 alpha:0.55].CGColor);
        [[UIColor colorWithWhite:0 alpha:0.35] setFill];
        [round fill];
        CGContextRestoreGState(c);
        CGContextSaveGState(c);
        [round addClip];
        // Block art stays sharp
        CGContextSetInterpolationQuality(c, badge.size.width <= 128 ? kCGInterpolationNone : kCGInterpolationHigh);
        [badge drawInRect:box];
        CGContextRestoreGState(c);
        [[UIColor colorWithWhite:1 alpha:0.22] setStroke];
        round.lineWidth = 3;
        [round stroke];
    }];
}

+ (NSString *)playLinkFor:(NSString *)profileName world:(NSString *)world {
    NSURLComponents *link = [NSURLComponents componentsWithString:@"crystall://play"];
    NSMutableArray *items = [NSMutableArray arrayWithObject:[NSURLQueryItem queryItemWithName:@"profile" value:profileName]];
    if (world) [items addObject:[NSURLQueryItem queryItemWithName:@"world" value:world]];
    link.queryItems = items;
    return link.URL.absoluteString;
}

+ (BOOL)inLiveContainer {
    return NSClassFromString(@"LCSharedUtils") != nil || [NSUserDefaults respondsToSelector:NSSelectorFromString(@"lcLaunchURL")];
}

// What the Home Screen icon opens: our own link, or (inside LiveContainer, which iOS knows instead
// of us) LiveContainer's link that starts Crystall and hands it ours
+ (NSString *)iconLinkFor:(NSString *)playLink {
    if (![self inLiveContainer]) return playLink;
    NSString *bundleName = NSBundle.mainBundle.bundlePath.lastPathComponent;
    NSString *wrapped = [[playLink dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    NSURLComponents *link = [NSURLComponents componentsWithString:@"livecontainer://livecontainer-launch"];
    link.queryItems = @[[NSURLQueryItem queryItemWithName:@"bundle-name" value:bundleName],
                        [NSURLQueryItem queryItemWithName:@"open-url" value:wrapped]];
    // + and / in base64 must survive the trip
    link.percentEncodedQuery = [link.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
    return link.URL.absoluteString;
}

+ (NSData *)profileWithLabel:(NSString *)label link:(NSString *)link icon:(UIImage *)icon {
    NSString *clipID = NSUUID.UUID.UUIDString, *profileID = NSUUID.UUID.UUIDString;
    NSDictionary *clip = @{
        @"PayloadType": @"com.apple.webClip.managed",
        @"PayloadVersion": @1,
        @"PayloadIdentifier": [@"com.crystall.shortcut.clip." stringByAppendingString:clipID],
        @"PayloadUUID": clipID,
        @"PayloadDisplayName": label,
        @"Label": label,
        @"URL": link,
        @"Icon": UIImagePNGRepresentation(icon) ?: [NSData data],
        @"IsRemovable": @YES,
        @"FullScreen": @NO,
        @"Precomposed": @YES,
        @"IgnoreManifestScope": @YES,
        // iOS hands a Web Clip to the default browser; Chrome and others do not pass app links on,
        // Safari does (it asks once whether to open Crystall)
        @"TargetApplicationBundleIdentifier": @"com.apple.mobilesafari"
    };
    NSDictionary *profile = @{
        @"PayloadContent": @[clip],
        @"PayloadType": @"Configuration",
        @"PayloadVersion": @1,
        @"PayloadIdentifier": [@"com.crystall.shortcut." stringByAppendingString:profileID],
        @"PayloadUUID": profileID,
        @"PayloadDisplayName": [NSString stringWithFormat:@"Crystall: %@", label],
        @"PayloadDescription": localize(@"crystall.shortcut.profile.description", nil),
        @"PayloadOrganization": @"Crystall",
        @"PayloadRemovalDisallowed": @NO
    };
    return [NSPropertyListSerialization dataWithPropertyList:profile format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
}

+ (void)makeShortcutFor:(NSString *)profileName world:(NSDictionary *)world scene:(NSString *)scene
    from:(UIViewController *)vc sourceView:(UIView *)sourceView {
    NSDictionary *profile = PLProfiles.current.profiles[profileName];
    NSString *label = world ? world[@"folder"] : (profile[@"name"] ?: profileName);
    UIImage *badge = [self badgeFor:profile world:world];
    activeRenderer = [CrystallIconRenderer new];
    [activeRenderer renderScene:scene in:vc.view done:^(UIImage *background) {
        activeRenderer = nil;
        UIImage *icon = [self iconWithBackground:background badge:badge];
        NSString *playLink = [self playLinkFor:profileName world:world[@"folder"]];
        NSData *data = [self profileWithLabel:label link:[self iconLinkFor:playLink] icon:icon];
        NSString *safe = [[label componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:?*\"<>|"]] componentsJoinedByString:@"_"];
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Crystall - %@.mobileconfig", safe]];
        if (![data writeToFile:path atomically:YES]) return;
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
        share.popoverPresentationController.sourceView = sourceView ?: vc.view;
        share.popoverPresentationController.sourceRect = sourceView ? sourceView.bounds : CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
        __weak UIViewController *weakVC = vc;
        share.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
            if (!completed) return;
            UIAlertController *steps = [UIAlertController alertControllerWithTitle:localize(@"crystall.shortcut.steps.title", nil)
                message:localize(@"crystall.shortcut.steps", nil) preferredStyle:UIAlertControllerStyleAlert];
            [steps addAction:[UIAlertAction actionWithTitle:localize(@"crystall.shortcut.copy_link", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                UIPasteboard.generalPasteboard.string = [self iconLinkFor:playLink];
            }]];
            // For a Shortcuts app icon: the same picture
            [steps addAction:[UIAlertAction actionWithTitle:localize(@"crystall.shortcut.save_icon", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                UIPasteboard.generalPasteboard.string = [self iconLinkFor:playLink];
                UIActivityViewController *save = [[UIActivityViewController alloc] initWithActivityItems:@[icon] applicationActivities:nil];
                save.popoverPresentationController.sourceView = weakVC.view;
                save.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(weakVC.view.bounds), CGRectGetMidY(weakVC.view.bounds), 1, 1);
                [weakVC presentViewController:save animated:YES completion:nil];
            }]];
            [steps addAction:[UIAlertAction actionWithTitle:localize(@"OK", nil) style:UIAlertActionStyleCancel handler:nil]];
            [weakVC presentViewController:steps animated:YES completion:nil];
        };
        [vc presentViewController:share animated:YES completion:nil];
    }];
}

#pragma mark Opening a shortcut

+ (BOOL)handleURL:(NSURL *)url {
    NSString *scheme = url.scheme.lowercaseString;
    // A LiveContainer link that reached us while running: the link it carries is ours
    if ([scheme hasPrefix:@"livecontainer"]) {
        for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
            if (![item.name isEqualToString:@"open-url"] || item.value.length == 0) continue;
            NSData *data = [[NSData alloc] initWithBase64EncodedString:item.value options:NSDataBase64DecodingIgnoreUnknownCharacters];
            NSString *inner = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
            return inner ? [self handleURL:[NSURL URLWithString:inner]] : NO;
        }
        return NO;
    }
    if (![scheme isEqualToString:@"crystall"] || ![url.host isEqualToString:@"play"]) return NO;
    // LiveContainer and iOS may both deliver the same link
    if ([url.absoluteString isEqualToString:lastHandled] && CACurrentMediaTime() - lastHandledAt < 10) return YES;
    lastHandled = url.absoluteString;
    lastHandledAt = CACurrentMediaTime();

    NSMutableDictionary *request = [NSMutableDictionary new];
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
        if (item.value.length) request[item.name] = item.value;
    }
    if (!request[@"profile"]) return YES;
    pendingPlay = request;
    [pendingTimer invalidate];
    __block int tries = 0;
    // At a cold start the launcher needs a moment to load its profiles and versions
    pendingTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        if ([self tryPendingPlay] || ++tries > 60) {
            [timer invalidate];
            pendingTimer = nil;
            pendingPlay = nil;
        }
    }];
    return YES;
}

+ (void)handleLaunchURLFromContainer {
    SEL getter = NSSelectorFromString(@"lcLaunchURL");
    if (![NSUserDefaults respondsToSelector:getter]) return;
    id (*call)(id, SEL) = (id (*)(id, SEL))[NSUserDefaults methodForSelector:getter];
    id value = call(NSUserDefaults.class, getter);
    NSURL *url = [value isKindOfClass:NSURL.class] ? value : ([value isKindOfClass:NSString.class] ? [NSURL URLWithString:value] : nil);
    if (url) [self handleURL:url];
}

+ (LauncherNavigationController *)findLauncherIn:(UIViewController *)vc {
    if (!vc) return nil;
    if ([vc isKindOfClass:LauncherNavigationController.class]) return (LauncherNavigationController *)vc;
    NSArray *children = vc.childViewControllers;
    if ([vc isKindOfClass:UISplitViewController.class]) children = ((UISplitViewController *)vc).viewControllers;
    for (UIViewController *child in children) {
        LauncherNavigationController *found = [self findLauncherIn:child];
        if (found) return found;
    }
    return nil;
}

+ (BOOL)tryPendingPlay {
    NSDictionary *request = pendingPlay;
    if (!request) return YES;
    UIWindow *window = UIWindow.mainWindow;
    LauncherNavigationController *nav = [self findLauncherIn:window.rootViewController];
    // Not ready yet, or a game is already running
    if (!nav || !nav.view.window || nav.presentedViewController) return NO;
    NSString *name = request[@"profile"];
    if (!PLProfiles.current.profiles[name]) return YES;
    if (![nav respondsToSelector:@selector(readyToPlay)] || ![nav readyToPlay]) return NO;
    [nav selectProfileNamed:name];
    if (request[@"world"]) {
        setenv(CSQuickPlayEnv, [request[@"world"] UTF8String], 1);
    } else {
        unsetenv(CSQuickPlayEnv);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [nav playFromHome];
    });
    return YES;
}

@end
