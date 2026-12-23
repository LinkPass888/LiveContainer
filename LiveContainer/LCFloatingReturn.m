//
//  LCFloatingReturn.m
//  Built-in floating return button (formerly the LCFloatingReturn tweak),
//  implemented directly in LiveContainer's source. This file is part of
//  LiveContainerShared, which both the host app and the LiveProcess
//  extension link, so the overlay runs in whichever process hosts the
//  guest — classic mode (the host process itself becomes the guest) and
//  multitask mode (the LiveProcess extension process) alike. It does not
//  go through TweakLoader injection, so guests with dontInjectTweakLoader
//  / dontLoadTweakLoader still get the button.
//
//  A single tap returns to the LiveContainer home screen; dragging
//  repositions the button and it snaps to the nearest screen edge. There
//  is deliberately no long-press settings entry; all configuration lives
//  in the app group defaults and is edited from LiveContainer's settings.
//

@import UIKit;
#import "LCFloatingReturn.h"
#import "utils.h"
#import "LCSharedUtils.h"
#import <math.h>

#pragma mark - Preferences (app group, shared with the settings UI)

static NSString *const kFRKeyEnabled = @"LCFloatingReturnEnabled";
static NSString *const kFRKeyStyle = @"LCFloatingReturnStyle";
static NSString *const kFRKeyAppearance = @"LCFloatingReturnAppearance";
static NSString *const kFRKeyScale = @"LCFloatingReturnScale";
static NSString *const kFRKeyOpacity = @"LCFloatingReturnOpacity";
static NSString *const kFRKeyEdgeMargin = @"LCFloatingReturnEdgeMargin";
static NSString *const kFRKeyCapsuleWidth = @"LCFloatingReturnCapsuleWidth";
static NSString *const kFRKeyCapsuleHeight = @"LCFloatingReturnCapsuleHeight";
static NSString *const kFRKeyIdleOpacity = @"LCFloatingReturnIdleOpacity";
static NSString *const kFRKeyRightSide = @"LCFloatingReturnRightSide";
static NSString *const kFRKeyYRatio = @"LCFloatingReturnYRatio";
static NSString *const kFRKeyHiddenApps = @"LCFloatingReturnHiddenApps";
static NSString *const kFRKeyHideInMultitask = @"LCFloatingReturnHideInMultitask";

typedef NS_ENUM(NSInteger, LCFloatingReturnStyle) {
    LCFloatingReturnStyleCapsule = 0,
    // 1 was the droplet style, removed; stored values read as capsule.
    LCFloatingReturnStyleCircle = 2,
};

static NSUserDefaults *FRPrefs(void) {
    return NSUserDefaults.lcSharedDefaults;
}

static CGFloat FRClamp(CGFloat v, CGFloat lo, CGFloat hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static BOOL FRBoolPref(NSString *key, BOOL fallback) {
    id value = [FRPrefs() objectForKey:key];
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback;
}

static CGFloat FRFloatPref(NSString *key, CGFloat fallback, CGFloat lo, CGFloat hi) {
    id value = [FRPrefs() objectForKey:key];
    return [value isKindOfClass:NSNumber.class]
        ? FRClamp((CGFloat)[value doubleValue], lo, hi) : fallback;
}

static LCFloatingReturnStyle FRStylePref(void) {
    id value = [FRPrefs() objectForKey:kFRKeyStyle];
    return [value isKindOfClass:NSNumber.class] && [value integerValue] == 2
        ? LCFloatingReturnStyleCircle : LCFloatingReturnStyleCapsule;
}

static NSInteger FRIntPref(NSString *key, NSInteger fallback, NSInteger lo, NSInteger hi) {
    id value = [FRPrefs() objectForKey:key];
    if (![value isKindOfClass:NSNumber.class]) return fallback;
    NSInteger v = [value integerValue];
    return v < lo ? lo : (v > hi ? hi : v);
}

#pragma mark - Overlay views

/// Full-screen container that only intercepts touches landing on the button.
@interface LCFloatingReturnHostView : UIView
@property (nonatomic, copy) void (^onLayout)(void);
@end

@implementation LCFloatingReturnHostView
- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.onLayout) self.onLayout();
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    for (UIView *sub in [self.subviews reverseObjectEnumerator]) {
        if (sub.hidden || !sub.userInteractionEnabled || sub.alpha <= 0.01) continue;
        UIView *hit = [sub hitTest:[self convertPoint:point toView:sub] withEvent:event];
        if (hit) return hit;
    }
    return nil;
}
@end

/// Root view controller whose view IS the passthrough host view. Putting
/// the host view under a plain UIViewController's full-screen view would
/// swallow every touch outside the button: the host returns nil, but the
/// root view's default hitTest then claims the touch for itself, leaving
/// the guest app unresponsive.
@interface LCFloatingReturnViewController : UIViewController
@end

@implementation LCFloatingReturnViewController
- (void)loadView {
    LCFloatingReturnHostView *host = [LCFloatingReturnHostView new];
    host.backgroundColor = UIColor.clearColor;
    self.view = host;
}
@end

/// Overlay window that never becomes key and only claims touches that
/// land on the button; everything else falls through to the guest app.
@interface LCFloatingReturnWindow : UIWindow
@end

@implementation LCFloatingReturnWindow
- (BOOL)canBecomeKeyWindow {
    return NO;
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // Ask the root host view directly instead of super: UIWindow's own
    // hitTest can claim touches through container views UIKit inserts
    // around the root view controller (seen on iPad), swallowing every
    // touch outside the button. The host view only returns the button.
    UIView *root = self.rootViewController.view;
    if (!root) return nil;
    return [root hitTest:[self convertPoint:point toView:root] withEvent:event];
}
@end

/// The button itself. Touch handling is manual so a plain tap (return) and
/// a drag (reposition) share one path with press feedback.
@interface LCFloatingReturnButtonView : UIView
@property (nonatomic, assign) BOOL docksLeft;
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic, copy) void (^onDragChanged)(CGPoint delta);
@property (nonatomic, copy) void (^onDragEnded)(void);
@end

@implementation LCFloatingReturnButtonView {
    CGPoint _touchStart;
    CGPoint _lastPoint;
    BOOL _dragging;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    // Keep at least 44pt of hit target inside the screen edge the button
    // docks to, plus some vertical slack.
    CGFloat width = MAX(44.0, CGRectGetWidth(self.bounds));
    CGFloat height = MAX(44.0, CGRectGetHeight(self.bounds) + 20.0);
    CGFloat x = self.docksLeft ? 0.0 : CGRectGetWidth(self.bounds) - width;
    CGRect hit = CGRectMake(x, (CGRectGetHeight(self.bounds) - height) * 0.5, width, height);
    return CGRectContainsPoint(hit, point);
}

- (void)setPressed:(BOOL)pressed {
    [UIView animateWithDuration:0.16 delay:0
                        options:UIViewAnimationOptionAllowUserInteraction |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         self.transform = pressed
                             ? CGAffineTransformMakeScale(0.92, 0.92)
                             : CGAffineTransformIdentity;
                     } completion:nil];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    _touchStart = [touches.anyObject locationInView:self.superview];
    _lastPoint = _touchStart;
    _dragging = NO;
    [self setPressed:YES];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    CGPoint point = [touches.anyObject locationInView:self.superview];
    if (!_dragging &&
        hypot(point.x - _touchStart.x, point.y - _touchStart.y) > 8.0) {
        _dragging = YES;
        [self setPressed:NO];
    }
    if (_dragging && self.onDragChanged) {
        self.onDragChanged(CGPointMake(point.x - _lastPoint.x,
                                       point.y - _lastPoint.y));
    }
    _lastPoint = point;
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self setPressed:NO];
    if (_dragging) {
        if (self.onDragEnded) self.onDragEnded();
    } else if (self.onTap) {
        self.onTap();
    }
    _dragging = NO;
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self setPressed:NO];
    if (_dragging && self.onDragEnded) self.onDragEnded();
    _dragging = NO;
}
@end

#pragma mark - Manager

@interface LCFloatingReturnManager : NSObject
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) LCFloatingReturnHostView *hostView;
@property (nonatomic, strong) LCFloatingReturnButtonView *button;
@property (nonatomic, strong) UIView *shadowView;
@property (nonatomic, strong) UIVisualEffectView *materialView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, strong) NSTimer *idleTimer;
@property (nonatomic, assign) BOOL idle;
+ (instancetype)shared;
- (void)installIfPossible;
@end

@implementation LCFloatingReturnManager

+ (instancetype)shared {
    static LCFloatingReturnManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [LCFloatingReturnManager new]; });
    return instance;
}

- (BOOL)shouldShow {
    // Guest processes only; the host UI overlay is handled by the app
    // itself, and the built-in SideStore keeps its own navigation.
    if (!NSUserDefaults.lcGuestAppId || NSUserDefaults.isSideStore) return NO;
    // Multitask guests (LiveProcess) hide the floating button by default;
    // the user can turn this off in the floating button settings.
    if (NSUserDefaults.isLiveProcess && FRBoolPref(kFRKeyHideInMultitask, YES)) return NO;
    if (!FRBoolPref(kFRKeyEnabled, YES)) return NO;
    // Per-app exclusions are stored by bundle folder name; apps installed
    // later show by default.
    id hidden = [FRPrefs() objectForKey:kFRKeyHiddenApps];
    if ([hidden isKindOfClass:NSArray.class]) {
        NSString *folder = NSBundle.mainBundle.bundlePath.lastPathComponent;
        if (folder.length && [hidden containsObject:folder]) return NO;
    }
    return YES;
}

- (UIWindowScene *)activeScene {
    UIWindowScene *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
        if (scene.activationState == UISceneActivationStateForegroundInactive) {
            fallback = (UIWindowScene *)scene;
        }
    }
    return fallback;
}

- (void)installIfPossible {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self installIfPossible]; });
        return;
    }
    if (NSUserDefaults.isLiveProcess && FRBoolPref(kFRKeyHideInMultitask, YES)) {
        self.window.hidden = YES;
        return;
    }
    if (![self shouldShow]) {
        self.window.hidden = YES;
        return;
    }
    UIWindowScene *scene = [self activeScene];
    if (!scene) return;

    if (!self.window || self.window.windowScene != scene) {
        UIWindow *window = [[LCFloatingReturnWindow alloc] initWithWindowScene:scene];
        window.frame = scene.coordinateSpace.bounds;
        window.windowLevel = UIWindowLevelAlert - 1;
        window.backgroundColor = UIColor.clearColor;
        // Root view is the passthrough host view itself, so touches
        // outside the button reach the guest app; the window also
        // refuses key status (see LCFloatingReturnWindow).
        window.rootViewController = [LCFloatingReturnViewController new];
        self.window = window;
        self.hostView = nil;
        self.button = nil;
    }
    if (!self.hostView) {
        LCFloatingReturnHostView *host =
            (LCFloatingReturnHostView *)self.window.rootViewController.view;
        __weak typeof(self) weakSelf = self;
        host.onLayout = ^{
            if (!weakSelf.dragging) [weakSelf layoutButtonAnimated:NO];
        };
        self.hostView = host;
    }
    [self ensureButton];
    self.window.hidden = NO;
    [self applyAppearance];
    if (!self.dragging) [self layoutButtonAnimated:NO];
    if (!self.idleTimer) [self scheduleIdle];
}

- (void)ensureButton {
    if (self.button && self.button.superview == self.hostView) return;

    LCFloatingReturnButtonView *button = [LCFloatingReturnButtonView new];
    button.backgroundColor = UIColor.clearColor;

    // Soft shadow lives on its own view so the material can clip.
    UIView *shadow = [UIView new];
    shadow.backgroundColor = UIColor.clearColor;
    shadow.layer.shadowColor = UIColor.blackColor.CGColor;
    shadow.layer.shadowOpacity = 0.18;
    shadow.layer.shadowRadius = 10.0;
    shadow.layer.shadowOffset = CGSizeMake(0, 3);
    shadow.userInteractionEnabled = NO;
    [button addSubview:shadow];

    UIVisualEffect *effect;
    BOOL liquidGlass = NO;
    if (@available(iOS 26.0, *)) {
        UIGlassEffect *glass =
            [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        glass.interactive = YES;
        effect = glass;
        liquidGlass = YES;
    } else {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
    }
    UIVisualEffectView *material = [[UIVisualEffectView alloc] initWithEffect:effect];
    material.clipsToBounds = YES;
    material.layer.cornerCurve = kCACornerCurveContinuous;
    // Liquid glass draws its own edge highlight; the hairline border
    // is only for the pre-iOS 26 material fallback.
    material.layer.borderWidth = liquidGlass ? 0.0 : 0.5;
    material.userInteractionEnabled = NO;
    [button addSubview:material];

    UIImageView *icon = [UIImageView new];
    icon.contentMode = UIViewContentModeCenter;
    icon.userInteractionEnabled = NO;
    [material.contentView addSubview:icon];


    __weak typeof(self) weakSelf = self;
    button.onTap = ^{
        [weakSelf wakeFromIdle];
        [weakSelf returnToLiveContainer];
    };
    button.onDragChanged = ^(CGPoint delta) {
        [weakSelf wakeFromIdle];
        [weakSelf dragBy:delta];
    };
    button.onDragEnded = ^{
        [weakSelf finishDrag];
        [weakSelf scheduleIdle];
    };

    [self.hostView addSubview:button];
    self.button = button;
    self.shadowView = shadow;
    self.materialView = material;
    self.iconView = icon;
}

- (CGSize)buttonSizeForStyle:(LCFloatingReturnStyle)style scale:(CGFloat)scale {
    if (style == LCFloatingReturnStyleCircle) {
        return CGSizeMake(round(46.0 * scale), round(46.0 * scale));
    }
    CGFloat width = FRFloatPref(kFRKeyCapsuleWidth, 22.0, 14.0, 40.0);
    CGFloat height = FRFloatPref(kFRKeyCapsuleHeight, 66.0, 36.0, 110.0);
    return CGSizeMake(round(width), round(height));
}

- (void)applyAppearance {
    if (!self.button) return;
    LCFloatingReturnStyle style = FRStylePref();
    CGFloat scale = FRFloatPref(kFRKeyScale, 1.0, 0.6, 1.8);
    NSInteger appearance = FRIntPref(kFRKeyAppearance, 0, 0, 2);
    BOOL rightSide = FRBoolPref(kFRKeyRightSide, YES);

    // Appearance override rides on the button so system materials, the
    // hairline border and the icon tint all follow it together.
    self.button.overrideUserInterfaceStyle =
        appearance == 1 ? UIUserInterfaceStyleLight
        : appearance == 2 ? UIUserInterfaceStyleDark
                          : UIUserInterfaceStyleUnspecified;
    CGFloat activeAlpha = FRFloatPref(kFRKeyOpacity, 0.78, 0.25, 1.0);
    CGFloat idleAlpha = MIN(activeAlpha,
                            FRFloatPref(kFRKeyIdleOpacity, 0.35, 0.1, 1.0));
    self.button.alpha = self.idle ? idleAlpha : activeAlpha;
    self.button.docksLeft = !rightSide;
    self.materialView.layer.borderColor =
        [UIColor.separatorColor colorWithAlphaComponent:0.6].CGColor;

    CGSize size = [self buttonSizeForStyle:style scale:scale];
    CACornerMask all = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner |
                       kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    self.materialView.layer.cornerRadius = size.width * 0.5;
    self.materialView.layer.maskedCorners = all;
    self.shadowView.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size.width, size.height)
                                   cornerRadius:self.materialView.layer.cornerRadius].CGPath;

    CGFloat symbolPt = FRClamp((style == LCFloatingReturnStyleCircle ? 19.0 : 13.0) * scale,
                               10.0, 27.0);
    UIImageSymbolConfiguration *cfg =
        [UIImageSymbolConfiguration configurationWithPointSize:symbolPt
                                                        weight:UIImageSymbolWeightSemibold];
    NSString *symbol = style == LCFloatingReturnStyleCircle
        ? @"house.fill"
        : (rightSide ? @"chevron.left" : @"chevron.right");
    self.iconView.image = [UIImage systemImageNamed:symbol withConfiguration:cfg];
    self.iconView.tintColor = UIColor.labelColor;
}

- (void)layoutButtonAnimated:(BOOL)animated {
    if (!self.button || !self.hostView) return;
    CGRect bounds = self.hostView.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;

    LCFloatingReturnStyle style = FRStylePref();
    CGFloat scale = FRFloatPref(kFRKeyScale, 1.0, 0.6, 1.8);
    BOOL rightSide = FRBoolPref(kFRKeyRightSide, YES);
    CGSize size = [self buttonSizeForStyle:style scale:scale];
    UIEdgeInsets safe = self.hostView.safeAreaInsets;

    CGFloat margin = style == LCFloatingReturnStyleCapsule ? 5.0 : 10.0;
    CGFloat storedMargin = FRFloatPref(kFRKeyEdgeMargin, -1.0, -1.0, 20.0);
    if (storedMargin >= 0.0) margin = storedMargin;
    CGFloat x = rightSide ? bounds.size.width - size.width - margin : margin;
    CGFloat minY = safe.top + 12.0;
    CGFloat maxY = MAX(minY, bounds.size.height - safe.bottom - size.height - 12.0);
    CGFloat yRatio = FRFloatPref(kFRKeyYRatio, 0.48, 0.08, 0.92);
    CGFloat y = FRClamp(bounds.size.height * yRatio - size.height * 0.5, minY, maxY);

    CGRect target = CGRectMake(x, y, size.width, size.height);
    void (^apply)(void) = ^{
        self.button.frame = target;
        self.shadowView.frame = self.button.bounds;
        self.materialView.frame = self.button.bounds;
        self.iconView.frame = self.materialView.bounds;
    };
    if (animated) {
        [UIView animateWithDuration:0.3 delay:0
             usingSpringWithDamping:0.82 initialSpringVelocity:0.3
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:apply completion:nil];
    } else {
        apply();
    }
}

- (void)scheduleIdle {
    [self.idleTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.idleTimer = [NSTimer scheduledTimerWithTimeInterval:3.0
                                                     repeats:NO
                                                       block:^(NSTimer *timer) {
        [weakSelf enterIdle];
    }];
}

- (void)enterIdle {
    self.idleTimer = nil;
    if (self.dragging) {
        [self scheduleIdle];
        return;
    }
    self.idle = YES;
    [UIView animateWithDuration:0.4 animations:^{ [self applyAppearance]; }];
}

- (void)wakeFromIdle {
    [self.idleTimer invalidate];
    self.idleTimer = nil;
    if (self.idle) {
        self.idle = NO;
        [UIView animateWithDuration:0.2 animations:^{ [self applyAppearance]; }];
    }
}

- (void)dragBy:(CGPoint)delta {
    if (!self.button || !self.hostView) return;
    self.dragging = YES;
    CGRect bounds = self.hostView.bounds;
    UIEdgeInsets safe = self.hostView.safeAreaInsets;
    CGPoint center = self.button.center;
    CGFloat halfW = self.button.bounds.size.width * 0.5;
    CGFloat halfH = self.button.bounds.size.height * 0.5;
    center.x = FRClamp(center.x + delta.x, halfW, bounds.size.width - halfW);
    center.y = FRClamp(center.y + delta.y, safe.top + halfH,
                       bounds.size.height - safe.bottom - halfH);
    self.button.center = center;
}

- (void)finishDrag {
    self.dragging = NO;
    if (!self.button || !self.hostView) return;
    CGRect bounds = self.hostView.bounds;
    if (bounds.size.height <= 0) return;
    BOOL rightSide = self.button.center.x >= bounds.size.width * 0.5;
    CGFloat ratio = FRClamp(self.button.center.y / bounds.size.height, 0.08, 0.92);
    [FRPrefs() setBool:rightSide forKey:kFRKeyRightSide];
    [FRPrefs() setDouble:ratio forKey:kFRKeyYRatio];
    [self applyAppearance];
    [self layoutButtonAnimated:YES];
}

- (void)returnToLiveContainer {
    if (NSUserDefaults.isLiveProcess) {
        // Multitask guest: bring the host to the front without ending
        // this guest's window.
        NSString *scheme = NSUserDefaults.lcAppUrlScheme;
        if (scheme.length) {
            NSURL *url = [NSURL URLWithString:
                [NSString stringWithFormat:@"%@://livecontainer-launch?bundle-name=ui", scheme]];
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }
        return;
    }
    NSUserDefaults *host = NSUserDefaults.lcUserDefaults;
    [host setObject:@"ui" forKey:@"selected"];
    [host removeObjectForKey:@"selectedContainer"];
    [host setBool:NO forKey:@"LCOpenSideStore"];
    BOOL accepted = [LCSharedUtils launchToGuestAppWithClassicMode:0];
    if (!accepted) {
        [host removeObjectForKey:@"selected"];
        NSLog(@"[LCFloatingReturn] Return to LiveContainer was rejected");
    }
}

@end

#pragma mark - Installation

void LCFloatingReturnInstall(void) {
    // Called from invokeAppMain right before the guest's main runs, in
    // both classic and LiveProcess (multitask) mode. Registering here —
    // instead of a load-time constructor — means the guest identity is
    // already known, and nothing depends on TweakLoader being injected
    // into the guest.
    // Multitask guests skip installation entirely unless the user opted in.
    if (NSUserDefaults.isLiveProcess && FRBoolPref(kFRKeyHideInMultitask, YES)) {
        return;
    }
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    LCFloatingReturnManager *manager = [LCFloatingReturnManager shared];
    for (NSNotificationName name in @[UIApplicationDidFinishLaunchingNotification,
                                      UIApplicationDidBecomeActiveNotification,
                                      UISceneDidActivateNotification]) {
        [center addObserverForName:name object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) {
                            (void)note;
                            [manager installIfPossible];
                        }];
    }
    [center addObserverForName:UISceneDidDisconnectNotification object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        if (note.object == manager.window.windowScene) {
                            manager.window.hidden = YES;
                            manager.window = nil;
                            manager.hostView = nil;
                            manager.button = nil;
                        }
                    }];
    });
}
