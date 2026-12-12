#import <UIKit/UIKit.h>

// The Home background (a picture, GIF or video) behind the whole launcher, not only Home:
// Mods & more, Profiles, Settings and the sidebar turn see-through and glassy over it.
// Home keeps drawing its own copy, so this one rests while Home is showing.
extern NSString *const CrystallBackdropChangedNotification;
// NSUserDefaults BOOL: a video background plays without sound
extern NSString *const CrystallBackdropMutedKey;

@interface CrystallBackdrop : NSObject

// Puts the wallpaper behind the launcher's split view and keeps it up to date
+ (void)installIn:(UIViewController *)split;

// The live wallpaper chosen in Settings (aurora, nebula, silk, overworld), or nil for none.
// It wins over a picked picture, and Home turns see-through over it.
+ (NSString *)liveWallpaper;

@end
