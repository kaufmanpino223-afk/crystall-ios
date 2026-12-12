#import "ControllerInput.h"
#import "../LauncherPreferences.h"
#import "../PLProfiles.h"
#import "../SurfaceViewController.h"
#import "../utils.h"
#import "../CrystallPadKeyboard.h"

#include "../glfw_keycodes.h"

// The game's controller input. It reads the controller once per frame instead of
// installing handlers, so that:
// - a button is let go with the same key it pressed, even if a menu opened or closed
//   in between (attack or walking no longer gets stuck after opening the inventory)
// - a controller that was already connected before the game started works too
// - movement and looking are smooth and do not depend on how often iOS sends updates

typedef struct {
    int code;          // GLFW_GAMEPAD_BUTTON_* (the codes the button layout files use)
    BOOL down;
    int heldKey;       // what the press sent, so the release sends the same
    BOOL heldInGame;
    CFTimeInterval repeatAt;
} PadButton;

enum {
    PB_A, PB_B, PB_X, PB_Y, PB_LB, PB_RB, PB_LT, PB_RT,
    PB_BACK, PB_START, PB_L3, PB_R3,
    PB_UP, PB_RIGHT, PB_DOWN, PB_LEFT,
    PB_COUNT
};

static PadButton buttons[PB_COUNT] = {
    {GLFW_GAMEPAD_BUTTON_A}, {GLFW_GAMEPAD_BUTTON_B}, {GLFW_GAMEPAD_BUTTON_X}, {GLFW_GAMEPAD_BUTTON_Y},
    {GLFW_GAMEPAD_BUTTON_LEFT_BUMPER}, {GLFW_GAMEPAD_BUTTON_RIGHT_BUMPER},
    {GLFW_GAMEPAD_BUTTON_LEFT_TRIGGER}, {GLFW_GAMEPAD_BUTTON_RIGHT_TRIGGER},
    {GLFW_GAMEPAD_BUTTON_BACK}, {GLFW_GAMEPAD_BUTTON_START},
    {GLFW_GAMEPAD_BUTTON_LEFT_THUMB}, {GLFW_GAMEPAD_BUTTON_RIGHT_THUMB},
    {GLFW_GAMEPAD_BUTTON_DPAD_UP}, {GLFW_GAMEPAD_BUTTON_DPAD_RIGHT},
    {GLFW_GAMEPAD_BUTTON_DPAD_DOWN}, {GLFW_GAMEPAD_BUTTON_DPAD_LEFT}
};

static NSArray *gameMap, *menuMap;
static BOOL leftShiftToggled;
static BOOL wasGrabbing, haveState;
static BOOL walkW, walkA, walkS, walkD;
static CFTimeInterval lastTick, fullTurnSince, lastScroll, keyboardWanted, hintShownAt;
static CGFloat scrollCarry;
// When the primary mouse button went down (0 while it is up). For a moment after that the
// left stick does not move the menu pointer, so a click lands where it was aimed: menus
// such as Petey Client's treat any pointer move of a few pixels during a click as a drag.
static CFTimeInterval primaryDownAt;
// Menus: true after the d-pad moved the keyboard focus, until the pointer moves again.
// Then A presses Enter on the focused button instead of clicking where the pointer is.
static BOOL keyboardFocus;
static BOOL keyboardShownByPad;

// Shared with the on-screen joystick (ControlJoystick.m): in menus it moves the pointer
// through these, and it sends Shift with its keys while sneaking is on
BOOL leftShiftHeld;
CGFloat lastXValue, lastYValue;
static CFTimeInterval lastJoystickTick;

@implementation ControllerInput

+ (void)initKeycodeTable {
    if (gameMap && menuMap) {
        return;
    }

    NSString *controlFile = [PLProfiles resolveKeyForCurrentProfile:@"defaultGamepadCtrl"];
    NSString *gamepadPath = [NSString stringWithFormat:@"%s/controlmap/gamepads/%@", getenv("AME_HOME"), controlFile];
    NSDictionary *gamepadJSON = parseJSONFromFile(gamepadPath);
    if (![gamepadJSON[@"mGameMappingList"] isKindOfClass:NSArray.class]) {
        // The chosen layout is missing or broken: use the built in one
        gamepadPath = [NSString stringWithFormat:@"%s/controlmap/gamepads/crystall.json", getenv("AME_HOME")];
        gamepadJSON = parseJSONFromFile(gamepadPath);
    }

    gameMap = [gamepadJSON[@"mGameMappingList"] isKindOfClass:NSArray.class] ? gamepadJSON[@"mGameMappingList"] : @[];
    menuMap = [gamepadJSON[@"mMenuMappingList"] isKindOfClass:NSArray.class] ? gamepadJSON[@"mMenuMappingList"] : @[];
}

// Kept for SurfaceViewController: reading happens in tick, nothing to install
+ (void)registerControllerCallbacks:(GCController *)controller {
    [self initKeycodeTable];
}

+ (void)unregisterControllerCallbacks:(GCController *)controller {
    if (![self gamepad]) {
        [self releaseEverything];
    }
}

+ (GCExtendedGamepad *)gamepad {
    GCController *current = nil;
    if (@available(iOS 14.0, *)) current = GCController.current;
    if (current.extendedGamepad) return current.extendedGamepad;
    for (GCController *controller in GCController.controllers) {
        if (controller.extendedGamepad) return controller.extendedGamepad;
    }
    return nil;
}

+ (int)keycodeFor:(int)button inGame:(BOOL)inGame {
    for (NSDictionary *entry in (inGame ? gameMap : menuMap)) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        if ([entry[@"gamepad_button"] intValue] == button) {
            return [entry[@"keycode"] intValue];
        }
    }
    return GLFW_KEY_UNKNOWN;
}

+ (SurfaceViewController *)surface {
    id root = UIWindow.mainWindow.rootViewController;
    return [root isKindOfClass:SurfaceViewController.class] ? root : nil;
}

#pragma mark - Sending

+ (void)send:(int)keycode pressed:(BOOL)pressed {
    switch (keycode) {
        case GLFW_KEY_UNKNOWN:
            break;
        case -GLFW_KEY_LEFT_SHIFT:
            // Toggle sneaking
            if (pressed) {
                leftShiftToggled = !leftShiftToggled;
                leftShiftHeld = leftShiftToggled;
                CallbackBridge_nativeSendKey(GLFW_KEY_LEFT_SHIFT, 0, leftShiftToggled, 0);
            }
            break;
        case SPECIALBTN_MOUSEPRI:
            primaryDownAt = pressed ? CACurrentMediaTime() : 0;
            CallbackBridge_nativeSendMouseButton(GLFW_MOUSE_BUTTON_LEFT, pressed, 0);
            break;
        case SPECIALBTN_MOUSEMID:
            CallbackBridge_nativeSendMouseButton(GLFW_MOUSE_BUTTON_MIDDLE, pressed, 0);
            break;
        case SPECIALBTN_MOUSESEC:
            CallbackBridge_nativeSendMouseButton(GLFW_MOUSE_BUTTON_RIGHT, pressed, 0);
            break;
        case SPECIALBTN_SCROLLUP:
            if (pressed) CallbackBridge_nativeSendScroll(0, 1);
            break;
        case SPECIALBTN_SCROLLDOWN:
            if (pressed) CallbackBridge_nativeSendScroll(0, -1);
            break;
        case SPECIALBTN_KEYBOARD:
            if (pressed) {
                if (CrystallPadKeyboard.current) {
                    [CrystallPadKeyboard.current dismiss];
                } else {
                    [self showPadKeyboardIn:[self surface]];
                }
            }
            break;
        case SPECIALBTN_VIRTUALMOUSE:
        case SPECIALBTN_TOGGLECTRL:
        case SPECIALBTN_MENU:
            break;
        default:
            if (keycode < 0) break;
            if (keycode == GLFW_KEY_LEFT_SHIFT) {
                leftShiftToggled = NO;
                leftShiftHeld = pressed;
            }
            CallbackBridge_nativeSendKey(keycode, 0, pressed, 0);
            break;
    }
}

+ (void)setWalkW:(BOOL)w a:(BOOL)a s:(BOOL)s d:(BOOL)d {
    if (w != walkW) CallbackBridge_nativeSendKey(GLFW_KEY_W, 0, w, 0);
    if (a != walkA) CallbackBridge_nativeSendKey(GLFW_KEY_A, 0, a, 0);
    if (s != walkS) CallbackBridge_nativeSendKey(GLFW_KEY_S, 0, s, 0);
    if (d != walkD) CallbackBridge_nativeSendKey(GLFW_KEY_D, 0, d, 0);
    walkW = w; walkA = a; walkS = s; walkD = d;
}

+ (void)releaseEverything {
    for (int i = 0; i < PB_COUNT; i++) {
        if (buttons[i].down) {
            buttons[i].down = NO;
            if (buttons[i].heldKey != -GLFW_KEY_LEFT_SHIFT) {
                [self send:buttons[i].heldKey pressed:NO];
            }
        }
    }
    [self setWalkW:NO a:NO s:NO d:NO];
    haveState = NO;
}

#pragma mark - Every frame

// The on-screen joystick in menus moves the pointer, as before
+ (void)tickTouchJoystick {
    CFTimeInterval now = CACurrentMediaTime();
    if (lastJoystickTick != 0 && !isGrabbing && (lastXValue != 0 || lastYValue != 0)) {
        CGFloat acceleration = MIN(1, pow(MathUtils_dist(0, 0, lastXValue, lastYValue), 2));
        CGFloat scale = (now - lastJoystickTick) / (1.0 / 60.0);
        SurfaceViewController *vc = [self surface];
        [vc sendTouchPoint:CGPointMake(lastXValue * acceleration * 18 * scale, -lastYValue * acceleration * 18 * scale) withEvent:ACTION_MOVE_MOTION];
    }
    lastJoystickTick = now;
}

+ (void)tick {
    [self tickTouchJoystick];
    GCExtendedGamepad *pad = [self gamepad];
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval dt = lastTick > 0 ? MIN(0.05, now - lastTick) : 1.0 / 60;
    lastTick = now;
    if (!pad) {
        if (haveState) [self releaseEverything];
        return;
    }
    SurfaceViewController *vc = [self surface];
    if (!vc) return;
    [self initKeycodeTable];

    BOOL grabbing = isGrabbing == JNI_TRUE;
    BOOL pressed[PB_COUNT] = {
        pad.buttonA.isPressed, pad.buttonB.isPressed, pad.buttonX.isPressed, pad.buttonY.isPressed,
        pad.leftShoulder.isPressed, pad.rightShoulder.isPressed,
        pad.leftTrigger.value > (buttons[PB_LT].down ? 0.2 : 0.35),
        pad.rightTrigger.value > (buttons[PB_RT].down ? 0.2 : 0.35),
        pad.buttonOptions.isPressed, pad.buttonMenu.isPressed,
        pad.leftThumbstickButton.isPressed, pad.rightThumbstickButton.isPressed,
        pad.dpad.up.isPressed, pad.dpad.right.isPressed, pad.dpad.down.isPressed, pad.dpad.left.isPressed
    };

    if (!haveState) {
        // First frame with this controller: buttons already held do nothing until let go
        haveState = YES;
        wasGrabbing = grabbing;
        for (int i = 0; i < PB_COUNT; i++) {
            buttons[i].down = pressed[i];
            buttons[i].heldKey = GLFW_KEY_UNKNOWN;
        }
        virtualMouseEnabled = YES;
        vc.mousePointerView.hidden = grabbing;
        [self greetController:pad in:vc];
        return;
    }

    if (grabbing != wasGrabbing) {
        wasGrabbing = grabbing;
        keyboardFocus = NO;
        scrollCarry = 0;
        if (grabbing && keyboardShownByPad) {
            // Back in the world (chat or a sign closed): put the keyboard away
            [CrystallPadKeyboard.current dismiss];
            keyboardShownByPad = NO;
        }
    }

    // Chat was opened with the controller: bring up the keyboard to type
    if (keyboardWanted > 0) {
        if (!grabbing) {
            keyboardWanted = 0;
            if (!CrystallPadKeyboard.current) {
                [self showPadKeyboardIn:vc];
            }
        } else if (now > keyboardWanted) {
            keyboardWanted = 0;
        }
    }

    [self tickMotion:pad grabbing:grabbing && !CrystallPadKeyboard.current dt:dt vc:vc];

    BOOL anyInput = NO;
    CrystallPadKeyboard *keyboard = CrystallPadKeyboard.current;
    for (int i = 0; i < PB_COUNT; i++) {
        PadButton *b = &buttons[i];
        BOOL isArrow = i >= PB_UP;
        if (keyboard) {
            // The controller keyboard is open: the buttons type, nothing goes to the game
            static NSString *const names[PB_COUNT] = {
                @"a", @"b", @"x", @"y", @"", @"", @"", @"",
                @"options", @"menu", @"options", @"",
                @"up", @"right", @"down", @"left"
            };
            if (pressed[i] && !b->down) {
                b->down = YES;
                b->heldKey = GLFW_KEY_UNKNOWN;
                b->repeatAt = now + 0.4;
                [keyboard press:names[i]];
                anyInput = YES;
            } else if (pressed[i] && b->down && b->heldKey == GLFW_KEY_UNKNOWN && (isArrow || i == PB_B) && now >= b->repeatAt) {
                b->repeatAt = now + 0.08;
                [keyboard press:names[i]];
            } else if (!pressed[i] && b->down) {
                b->down = NO;
                [self send:b->heldKey pressed:NO];
                b->heldKey = GLFW_KEY_UNKNOWN;
            }
            continue;
        }
        if (pressed[i] && !b->down) {
            b->down = YES;
            b->heldInGame = grabbing;
            b->repeatAt = now + 0.4;
            int key = [self keycodeFor:b->code inGame:grabbing];
            if (!grabbing && key == SPECIALBTN_MOUSEPRI && i == PB_A && keyboardFocus) {
                key = GLFW_KEY_ENTER;
            }
            if (!grabbing && (key == GLFW_KEY_DPAD_UP || key == GLFW_KEY_DPAD_DOWN || key == GLFW_KEY_DPAD_LEFT || key == GLFW_KEY_DPAD_RIGHT || key == GLFW_KEY_TAB)) {
                keyboardFocus = YES;
            }
            if (grabbing && (key == GLFW_KEY_T || key == GLFW_KEY_SLASH)) {
                keyboardWanted = now + 1.0;
            }
            b->heldKey = key;
            [self send:key pressed:YES];
            anyInput = YES;
        } else if (pressed[i] && b->down && isArrow && !grabbing && now >= b->repeatAt) {
            // Holding the d-pad in a menu keeps moving, like holding an arrow key
            b->repeatAt = now + 0.08;
            int key = b->heldKey;
            if (key >= 0 && key != GLFW_KEY_UNKNOWN) {
                CallbackBridge_nativeSendKey(key, 0, 2 /* GLFW_REPEAT */, 0);
            }
        } else if (!pressed[i] && b->down) {
            b->down = NO;
            [self send:b->heldKey pressed:NO];
            b->heldKey = GLFW_KEY_UNKNOWN;
        }
    }

    float lx = pad.leftThumbstick.xAxis.value, ly = pad.leftThumbstick.yAxis.value;
    float rx = pad.rightThumbstick.xAxis.value, ry = pad.rightThumbstick.yAxis.value;
    float leftMag = sqrtf(lx * lx + ly * ly), rightMag = sqrtf(rx * rx + ry * ry);

    if (keyboard) {
        // The left stick picks keys too
        [self setWalkW:NO a:NO s:NO d:NO];
        static NSString *stickDir;
        static CFTimeInterval stickRepeatAt;
        NSString *dir = nil;
        if (leftMag > 0.6) {
            dir = fabsf(lx) > fabsf(ly) ? (lx > 0 ? @"right" : @"left") : (ly > 0 ? @"up" : @"down");
        } else if (leftMag > 0.35 && stickDir) {
            dir = stickDir;
        }
        if (dir && ![dir isEqualToString:stickDir ?: @""]) {
            [keyboard press:dir];
            stickRepeatAt = now + 0.35;
        } else if (dir && now >= stickRepeatAt) {
            [keyboard press:dir];
            stickRepeatAt = now + 0.09;
        }
        stickDir = dir;
        return;
    }

    if (grabbing) {
        // Walking: the left stick in 8 directions
        if (leftMag > 0.3) {
            float angle = atan2f(ly, lx);
            int dir = ((int)lroundf(angle / (float)(M_PI / 4)) + 8) % 8; // 0 = east, 2 = north
            [self setWalkW:(dir == 1 || dir == 2 || dir == 3)
                         a:(dir == 3 || dir == 4 || dir == 5)
                         s:(dir == 5 || dir == 6 || dir == 7)
                         d:(dir == 7 || dir == 0 || dir == 1)];
            anyInput = YES;
        } else {
            [self setWalkW:NO a:NO s:NO d:NO];
        }

        // Looking: the right stick, slow near the middle for aiming and faster
        // when held all the way for a while, so turning around is quick
        if (rightMag > 0.1) {
            float strength = MIN(1, (rightMag - 0.1) / 0.85);
            float curve = powf(strength, 1.8);
            if (strength > 0.97) {
                if (fullTurnSince == 0) fullTurnSince = now;
                curve *= 1 + MIN(0.7, (now - fullTurnSince) * 1.4);
            } else {
                fullTurnSince = 0;
            }
            float speed = 820 * curve * getPrefFloat(@"control.controller_look_speed") / 100.0;
            float invert = getPrefBool(@"control.controller_invert_y") ? -1 : 1;
            CGPoint delta = CGPointMake(rx / rightMag * speed * dt, -ry / rightMag * speed * dt * invert);
            [vc sendTouchPoint:delta withEvent:ACTION_MOVE_MOTION];
            anyInput = YES;
        } else {
            fullTurnSince = 0;
        }
    } else {
        [self setWalkW:NO a:NO s:NO d:NO];
        fullTurnSince = 0;

        // Menus: the left stick moves the pointer
        BOOL clickSettling = primaryDownAt > 0 && now - primaryDownAt < 0.25;
        if (leftMag > 0.12 && !clickSettling) {
            float strength = MIN(1, (leftMag - 0.12) / 0.83);
            float speed = (160 + 1150 * powf(strength, 1.7)) * getPrefFloat(@"control.controller_cursor_speed") / 100.0;
            [vc controllerMoveCursorBy:CGPointMake(lx / leftMag * speed * dt, -ly / leftMag * speed * dt)];
            keyboardFocus = NO;
            anyInput = YES;
        }

        // ...and the right stick scrolls (lists, the creative inventory)
        if (fabsf(ry) > 0.25) {
            scrollCarry += ry * 14 * dt;
            if (fabs(scrollCarry) >= 1 && now - lastScroll > 0.03) {
                CGFloat steps = scrollCarry > 0 ? floor(scrollCarry) : ceil(scrollCarry);
                CallbackBridge_nativeSendScroll(0, steps);
                scrollCarry -= steps;
                lastScroll = now;
            }
            anyInput = YES;
        } else {
            scrollCarry = 0;
        }
    }

    if (anyInput) {
        [self showHintIn:vc];
    }
}

#pragma mark - Typing with the controller

+ (void)showPadKeyboardIn:(SurfaceViewController *)vc {
    if (!vc || CrystallPadKeyboard.current) return;
    // The iPad keyboard would cover it
    [vc controllerSetKeyboardShown:NO];
    static NSMutableString *typed;
    typed = [NSMutableString new];
    CrystallPadKeyboard *keyboard = [CrystallPadKeyboard showIn:vc.rootView ?: vc.view];
    keyboard.placeholder = localize(@"crystall.controller.type_here", nil);
    keyboard.insert = ^(NSString *text) {
        [typed appendString:text];
        for (NSUInteger i = 0; i < text.length; i++) {
            CallbackBridge_nativeSendChar([text characterAtIndex:i]);
        }
    };
    keyboard.backspace = ^{
        if (typed.length) {
            [typed deleteCharactersInRange:[typed rangeOfComposedCharacterSequenceAtIndex:typed.length - 1]];
        }
        CallbackBridge_nativeSendKey(GLFW_KEY_BACKSPACE, 0, 1, 0);
        CallbackBridge_nativeSendKey(GLFW_KEY_BACKSPACE, 0, 0, 0);
    };
    keyboard.enter = ^{
        [typed setString:@""];
        CallbackBridge_nativeSendKey(GLFW_KEY_ENTER, 0, 1, 0);
        CallbackBridge_nativeSendKey(GLFW_KEY_ENTER, 0, 0, 0);
    };
    keyboard.currentText = ^NSString *{
        return typed;
    };
    keyboard.closed = ^{
        keyboardShownByPad = NO;
    };
    [keyboard refreshText];
    keyboardShownByPad = YES;
}

#pragma mark - Motion aiming, light and battery

// Controllers with motion sensors (DualSense, DualShock 4, Switch Pro) can aim by tilting
+ (void)tickMotion:(GCExtendedGamepad *)pad grabbing:(BOOL)grabbing dt:(CFTimeInterval)dt vc:(SurfaceViewController *)vc {
    GCMotion *motion = pad.controller.motion;
    if (!motion) return;
    BOOL wanted = getPrefBool(@"control.controller_motion_aim");
    if (@available(iOS 14.0, *)) {
        if (motion.sensorsRequireManualActivation && motion.sensorsActive != wanted) {
            motion.sensorsActive = wanted;
        }
        if (!motion.hasRotationRate) return;
    }
    if (!wanted || !grabbing) return;
    GCRotationRate rate = motion.rotationRate;
    // Radians per second; small values are sensor noise
    double yaw = fabs(rate.y) > 0.03 ? rate.y : 0;
    double pitch = fabs(rate.x) > 0.03 ? rate.x : 0;
    if (yaw == 0 && pitch == 0) return;
    double speed = 520 * getPrefFloat(@"control.controller_motion_speed") / 100.0;
    double invert = getPrefBool(@"control.controller_invert_y") ? -1 : 1;
    [vc sendTouchPoint:CGPointMake(-yaw * speed * dt, -pitch * speed * dt * invert) withEvent:ACTION_MOVE_MOTION];
}

+ (void)greetController:(GCExtendedGamepad *)pad in:(SurfaceViewController *)vc {
    GCController *controller = pad.controller;
    if (@available(iOS 14.0, *)) {
        // Crystall's purple on controllers with a light bar
        controller.light.color = [[GCColor alloc] initWithRed:0.62 green:0.35 blue:0.95];
        GCDeviceBattery *battery = controller.battery;
        if (battery && battery.batteryState != GCDeviceBatteryStateCharging && battery.batteryState != GCDeviceBatteryStateFull &&
            battery.batteryLevel > 0 && battery.batteryLevel < 0.2) {
            [self showToast:[NSString stringWithFormat:localize(@"crystall.controller.battery_low", nil), (int)lroundf(battery.batteryLevel * 100)]
                         in:vc seconds:5];
        }
    }
}

#pragma mark - Which button does what

+ (void)showHintIn:(SurfaceViewController *)vc {
    if (hintShownAt > 0) return;
    hintShownAt = CACurrentMediaTime();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSInteger shown = [defaults integerForKey:@"crystall.gameControllerHintCount"];
    if (shown >= 3) return;
    [defaults setInteger:shown + 1 forKey:@"crystall.gameControllerHintCount"];
    [self showToast:localize(@"crystall.controller.game_hint", nil) in:vc seconds:7];
}

+ (void)showToast:(NSString *)text in:(SurfaceViewController *)vc seconds:(NSTimeInterval)seconds {
    if (!vc) return;
    UILabel *hint = [UILabel new];
    hint.text = text;
    hint.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    hint.textColor = UIColor.whiteColor;
    hint.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.85];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.numberOfLines = 0;
    hint.layer.cornerRadius = 14;
    hint.layer.masksToBounds = YES;
    hint.userInteractionEnabled = NO;
    UIView *root = vc.rootView ?: vc.view;
    CGFloat width = MIN(root.bounds.size.width - 40, 760);
    CGSize size = [hint sizeThatFits:CGSizeMake(width - 28, CGFLOAT_MAX)];
    CGFloat w = MIN(width, size.width + 32);
    hint.frame = CGRectMake((root.bounds.size.width - w) / 2, root.safeAreaInsets.top + 12, w, size.height + 16);
    hint.alpha = 0;
    [root addSubview:hint];
    [UIView animateWithDuration:0.3 animations:^{ hint.alpha = 1; } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.5 delay:seconds options:0 animations:^{ hint.alpha = 0; } completion:^(BOOL done) {
            [hint removeFromSuperview];
        }];
    }];
}

@end
