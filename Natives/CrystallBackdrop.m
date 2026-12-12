#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#import "CrystallBackdrop.h"
#import "LauncherNewsViewController.h"
#import "LauncherPreferences.h"

NSString *const CrystallBackdropChangedNotification = @"CrystallBackdropChanged";

// Same place Home keeps it: {kind: image|video, file: name in AME_HOME/crystall} or {kind, url}
static NSString *const CBKey = @"crystall.homeBackground";
NSString *const CrystallBackdropMutedKey = @"crystall.homeBackgroundMuted";

static const void *CBOriginalColorKey = &CBOriginalColorKey;
static const void *CBOriginalStyleKey = &CBOriginalStyleKey;

@interface CrystallBackdropView : UIView
@property(nonatomic) UIImageView *imageView;
@property(nonatomic) AVQueuePlayer *player;
@property(nonatomic) AVPlayerLooper *looper;
@property(nonatomic) AVPlayerLayer *playerLayer;
@property(nonatomic) CAGradientLayer *dim;
@property(nonatomic, copy) NSString *loadedKey;
// A live wallpaper: wallpaper.html from the app, drawn on the GPU
@property(nonatomic) WKWebView *live;
@property(nonatomic) BOOL livePlaying;
@end

@implementation CrystallBackdropView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.userInteractionEnabled = NO;
    self.backgroundColor = UIColor.blackColor;
    self.clipsToBounds = YES;
    _imageView = [[UIImageView alloc] initWithFrame:self.bounds];
    _imageView.contentMode = UIViewContentModeScaleAspectFill;
    _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:_imageView];
    // Darker towards the bottom, like Home, so text stays readable
    _dim = [CAGradientLayer layer];
    _dim.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.25].CGColor, (id)[UIColor colorWithWhite:0 alpha:0.55].CGColor];
    [self.layer addSublayer:_dim];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.playerLayer.frame = self.bounds;
    self.dim.frame = self.bounds;
    [CATransaction commit];
}

- (void)clear {
    [self.live removeFromSuperview];
    self.live = nil;
    self.livePlaying = NO;
    [self.player pause];
    [self.playerLayer removeFromSuperlayer];
    self.looper = nil;
    self.player = nil;
    self.playerLayer = nil;
    self.imageView.image = nil;
}

- (void)showSaved:(NSDictionary *)saved {
    NSString *kind = saved[@"kind"];
    NSURL *url = nil;
    if ([saved[@"file"] isKindOfClass:NSString.class]) {
        url = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%s/crystall/%@", getenv("AME_HOME"), [saved[@"file"] lastPathComponent]]];
    } else if ([saved[@"url"] isKindOfClass:NSString.class]) {
        url = [NSURL URLWithString:saved[@"url"]];
    }
    NSString *key = [NSString stringWithFormat:@"%@|%@", kind, url.absoluteString];
    if ([key isEqualToString:self.loadedKey]) return;
    self.loadedKey = key;
    [self clear];
    [self setDimTop:0.25 bottom:0.55];
    if (!url) return;

    if ([kind isEqualToString:@"video"]) {
        AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
        self.player = [AVQueuePlayer queuePlayerWithItems:@[]];
        self.player.muted = [NSUserDefaults.standardUserDefaults boolForKey:CrystallBackdropMutedKey];
        self.player.preventsDisplaySleepDuringVideoPlayback = NO;
        self.looper = [AVPlayerLooper playerLooperWithPlayer:self.player templateItem:item];
        self.playerLayer = [AVPlayerLayer playerLayerWithPlayer:self.player];
        self.playerLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
        self.playerLayer.frame = self.bounds;
        [self.layer insertSublayer:self.playerLayer above:self.imageView.layer];
        [self.player play];
        return;
    }
    __weak CrystallBackdropView *weakSelf = self;
    void (^show)(NSData *) = ^(NSData *data) {
        UIImage *image = [CrystallBackdropView imageFromData:data];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![weakSelf.loadedKey isEqualToString:key]) return;
            weakSelf.imageView.image = image;
        });
    };
    if (url.isFileURL) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ show([NSData dataWithContentsOfURL:url]); });
    } else {
        [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) { show(data); }] resume];
    }
}

- (void)setDimTop:(CGFloat)top bottom:(CGFloat)bottom {
    self.dim.colors = @[(id)[UIColor colorWithWhite:0 alpha:top].CGColor, (id)[UIColor colorWithWhite:0 alpha:bottom].CGColor];
}

- (void)showLive:(NSString *)name {
    NSString *key = [@"live|" stringByAppendingString:name];
    if ([key isEqualToString:self.loadedKey] && self.live) return;
    self.loadedKey = key;
    [self clear];
    NSURL *file = [NSBundle.mainBundle URLForResource:@"wallpaper" withExtension:@"html"];
    if (!file) return;
    NSURLComponents *url = [NSURLComponents componentsWithURL:file resolvingAgainstBaseURL:NO];
    url.query = [@"w=" stringByAppendingString:name];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.suppressesIncrementalRendering = YES;
    self.live = [[WKWebView alloc] initWithFrame:self.bounds configuration:config];
    self.live.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.live.userInteractionEnabled = NO;
    self.live.opaque = NO;
    self.live.backgroundColor = UIColor.blackColor;
    self.live.scrollView.scrollEnabled = NO;
    self.live.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self insertSubview:self.live aboveSubview:self.imageView];
    [self.live loadFileURL:url.URL allowingReadAccessToURL:file.URLByDeletingLastPathComponent];
    self.livePlaying = YES;
    // The moving pictures are brighter than a photo: a lighter veil keeps them alive
    [self setDimTop:0.08 bottom:0.4];
}

// Pictures, and GIFs as moving pictures
+ (UIImage *)imageFromData:(NSData *)data {
    if (data.length == 0) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return [UIImage imageWithData:data];
    size_t count = CGImageSourceGetCount(source);
    UIImage *result = nil;
    if (count > 1) {
        NSMutableArray *frames = [NSMutableArray new];
        double total = 0;
        NSDictionary *options = @{(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @1400};
        for (size_t i = 0; i < MIN(count, (size_t)240); i++) {
            CGImageRef frame = CGImageSourceCreateThumbnailAtIndex(source, i, (__bridge CFDictionaryRef)options);
            if (!frame) continue;
            [frames addObject:[UIImage imageWithCGImage:frame]];
            CGImageRelease(frame);
            NSDictionary *props = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(source, i, NULL);
            NSDictionary *gif = props[(id)kCGImagePropertyGIFDictionary];
            double delay = [gif[(id)kCGImagePropertyGIFUnclampedDelayTime] doubleValue] ?: [gif[(id)kCGImagePropertyGIFDelayTime] doubleValue];
            total += delay > 0.01 ? delay : 0.1;
        }
        if (frames.count) result = [UIImage animatedImageWithImages:frames duration:total];
    }
    CFRelease(source);
    return result ?: [UIImage imageWithData:data];
}

// shown: the picture is visible; playing: a video runs (and is heard, unless muted in the background menu)
- (void)setShown:(BOOL)shown playing:(BOOL)playing {
    self.hidden = !shown;
    if (self.live && self.livePlaying != (shown && playing)) {
        self.livePlaying = shown && playing;
        [self.live evaluateJavaScript:self.livePlaying ? @"window.wallpaper && wallpaper.resume()" : @"window.wallpaper && wallpaper.pause()" completionHandler:nil];
    }
    self.player.muted = [NSUserDefaults.standardUserDefaults boolForKey:CrystallBackdropMutedKey];
    if (!playing) {
        if (self.player.rate != 0) [self.player pause];
    } else if (self.player.rate == 0) {
        [self.player play];
    }
}

@end

#pragma mark -

@interface CrystallBackdrop ()
@property(nonatomic, weak) UIViewController *split;
@property(nonatomic) CrystallBackdropView *view;
@property(nonatomic) NSTimer *timer;
@property(nonatomic) NSHashTable<UIView *> *changed;
@property(nonatomic) BOOL active;
@end

static CrystallBackdrop *shared;

@implementation CrystallBackdrop

+ (NSString *)liveWallpaper {
    id name = getPrefObject(@"general.wallpaper");
    return [@[@"aurora", @"nebula", @"silk", @"overworld"] containsObject:name] ? name : nil;
}

+ (void)installIn:(UIViewController *)split {
    if (!shared) {
        shared = [CrystallBackdrop new];
        shared.changed = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserver:shared selector:@selector(refresh) name:CrystallBackdropChangedNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:shared selector:@selector(refresh) name:CrystallHomeNeedsRefreshNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:shared selector:@selector(refresh) name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    shared.split = split;
    if (shared.view.superview != split.view) {
        [shared.view removeFromSuperview];
        shared.view = [[CrystallBackdropView alloc] initWithFrame:split.view.bounds];
        shared.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [split.view insertSubview:shared.view atIndex:0];
    }
    [shared refresh];
}

- (void)refresh {
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:CBKey];
    NSString *live = CrystallBackdrop.liveWallpaper;
    BOOL active = (live || [saved[@"kind"] isKindOfClass:NSString.class]) && self.split.view.window != nil;
    if (active) {
        if (live) [self.view showLive:live]; else [self.view showSaved:saved];
    }
    if (active == self.active) {
        if (active) [self tick];
        return;
    }
    self.active = active;
    self.view.hidden = !active;
    [self.timer invalidate];
    self.timer = nil;
    UIViewController *split = self.split;
    if (active) {
        // The launcher turns dark and glassy over a picture, like Home, whatever the system look
        if (!objc_getAssociatedObject(split, CBOriginalStyleKey)) {
            objc_setAssociatedObject(split, CBOriginalStyleKey, @(split.overrideUserInterfaceStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        split.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        __weak CrystallBackdrop *weakSelf = self;
        self.timer = [NSTimer scheduledTimerWithTimeInterval:0.4 repeats:YES block:^(NSTimer *t) { [weakSelf tick]; }];
        [self tick];
    } else {
        [self.view clear];
        self.view.loadedKey = nil;
        NSNumber *style = objc_getAssociatedObject(split, CBOriginalStyleKey);
        split.overrideUserInterfaceStyle = style ? style.integerValue : UIUserInterfaceStyleUnspecified;
        objc_setAssociatedObject(split, CBOriginalStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self restoreAll];
    }
}

// Makes a view see-through, remembering its own colour for later
- (void)clearBackgroundOf:(UIView *)view {
    if (!view) return;
    if (![self.changed containsObject:view]) {
        objc_setAssociatedObject(view, CBOriginalColorKey, view.backgroundColor ?: (id)NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self.changed addObject:view];
    }
    if (view.backgroundColor != UIColor.clearColor) view.backgroundColor = UIColor.clearColor;
}

- (void)glassCell:(UITableViewCell *)cell {
    if (![self.changed containsObject:cell]) {
        objc_setAssociatedObject(cell, CBOriginalColorKey, @"glass", OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self.changed addObject:cell];
    }
    UIColor *glass = [UIColor colorWithRed:0.11 green:0.11 blue:0.12 alpha:0.66];
    UIBackgroundConfiguration *background = cell.backgroundConfiguration;
    if (background) {
        if (![background.backgroundColor isEqual:glass] || background.visualEffect == nil) {
            background.backgroundColor = glass;
            background.visualEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
            cell.backgroundConfiguration = background;
        }
    } else if (![cell.backgroundColor isEqual:glass]) {
        cell.backgroundColor = glass;
    }
}

- (void)makeSeeThrough:(UIViewController *)vc {
    if (!vc) return;
    if ([vc isKindOfClass:LauncherNewsViewController.class]) {
        // Home draws a picture itself, but shows a live wallpaper through its page
        if (self.view.live) [self clearBackgroundOf:vc.view];
        return;
    }
    [self clearBackgroundOf:vc.view];
    UITableView *table = [vc isKindOfClass:UITableViewController.class] ? ((UITableViewController *)vc).tableView : nil;
    if (!table) {
        for (UIView *sub in vc.view.subviews) if ([sub isKindOfClass:UITableView.class]) { table = (UITableView *)sub; break; }
    }
    if (table) {
        [self clearBackgroundOf:table];
        table.backgroundView = nil;
        // Grouped lists get glass rows; plain ones (the sidebar) just float over the picture
        if (table.style != UITableViewStylePlain) {
            for (UITableViewCell *cell in table.visibleCells) [self glassCell:cell];
        } else {
            for (UITableViewCell *cell in table.visibleCells) [self clearBackgroundOf:cell];
        }
    }
    for (UIView *sub in vc.view.subviews) {
        if ([sub isKindOfClass:WKWebView.class]) {
            WKWebView *web = (WKWebView *)sub;
            web.opaque = NO;
            [self clearBackgroundOf:web];
            [self clearBackgroundOf:web.scrollView];
            [web evaluateJavaScript:@"document.documentElement.classList.add('seethrough')" completionHandler:nil];
        }
    }
}

- (void)tick {
    UIViewController *split = self.split;
    if (!self.active) return;
    // While a game runs the launcher is gone: the video and its sound stop, and a live
    // wallpaper is let go entirely, so the game gets its memory and graphics power
    if (!split.view.window) {
        if (self.view.live) { [self.view clear]; self.view.loadedKey = nil; }
        [self.view setShown:NO playing:NO];
        return;
    }
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        [self.view setShown:NO playing:NO];
        return;
    }
    NSString *live = CrystallBackdrop.liveWallpaper;
    if (live) [self.view showLive:live];
    NSArray *columns = [split valueForKey:@"viewControllers"];
    UINavigationController *detail = [columns.lastObject isKindOfClass:UINavigationController.class] ? columns.lastObject : nil;
    // Home draws its own (silent) copy of the picture: this one hides meanwhile, unless the sidebar
    // shows, but keeps playing so the sound goes on without a break
    BOOL homeShowing = [detail.topViewController isKindOfClass:LauncherNewsViewController.class];
    BOOL sidebarShown = columns.count >= 2 && [split isKindOfClass:UISplitViewController.class] &&
        ((UISplitViewController *)split).displayMode != UISplitViewControllerDisplayModeSecondaryOnly;
    [self.view setShown:live || !(homeShowing && !sidebarShown) playing:YES];
    for (UINavigationController *nav in columns) {
        if (![nav isKindOfClass:UINavigationController.class]) continue;
        [self clearBackgroundOf:nav.view];
        [self makeSeeThrough:nav.topViewController];
    }
    [split.view sendSubviewToBack:self.view];
}

- (void)restoreAll {
    for (UIView *view in self.changed.allObjects) {
        id original = objc_getAssociatedObject(view, CBOriginalColorKey);
        if ([original isEqual:@"glass"]) {
            UITableViewCell *cell = (UITableViewCell *)view;
            if (cell.backgroundConfiguration) {
                cell.backgroundConfiguration = [UIBackgroundConfiguration listGroupedCellConfiguration];
            } else {
                cell.backgroundColor = nil;
            }
        } else {
            view.backgroundColor = [original isKindOfClass:UIColor.class] ? original : nil;
        }
        if ([view isKindOfClass:WKWebView.class]) {
            [(WKWebView *)view evaluateJavaScript:@"document.documentElement.classList.remove('seethrough')" completionHandler:nil];
        }
        objc_setAssociatedObject(view, CBOriginalColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [self.changed removeAllObjects];
}

@end
