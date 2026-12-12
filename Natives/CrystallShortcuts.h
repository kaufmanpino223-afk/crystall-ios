#import <UIKit/UIKit.h>

// Home Screen icons that start an instance, or go straight into one of its worlds.
// The icon is a Web Clip in a configuration profile: it opens
//   crystall://play?profile=<name>[&world=<save folder>]
// (inside LiveContainer, wrapped in a livecontainer:// launch link), and its picture
// is one of the live wallpapers with the instance's or world's icon on top.
@interface CrystallShortcuts : NSObject

// Asks what the icon should open and how it should look, then hands over the profile to install
+ (void)addToHomeScreen:(NSString *)profileName from:(UIViewController *)vc sourceView:(UIView *)sourceView;

// A crystall:// link (or a livecontainer:// one carrying it). Returns NO if it is not ours.
+ (BOOL)handleURL:(NSURL *)url;

// LiveContainer keeps the link it launched us with: picks it up once at start
+ (void)handleLaunchURLFromContainer;

@end
