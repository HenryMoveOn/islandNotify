// SPDX-License-Identifier: MIT
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <os/log.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <UserNotifications/UserNotifications.h>
#import <AudioToolbox/AudioToolbox.h>

static os_log_t IslandLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create(APELIN_PACKAGE_ID, "tweak"); });
    return log;
}

static NSString * const kPrefsDomain = @"com.qweasdhxy.islandnotify";
static NSString * const kPrefsChanged = @"com.qweasdhxy.islandnotify/prefsChanged";
static NSDictionary *IslandPrefs(void) {
    // cfprefsd answers for this domain inside SpringBoard's sandbox; reading the
    // plist path directly returned nothing there, so the sliders had no effect.
    NSDictionary *prefs = (__bridge_transfer NSDictionary *)CFPreferencesCopyMultiple(NULL,
        (__bridge CFStringRef)kPrefsDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (prefs.count) return prefs;
    prefs = [NSDictionary dictionaryWithContentsOfFile:
        @"/var/mobile/Library/Preferences/com.qweasdhxy.islandnotify.plist"];
    return prefs ?: @{};
}
static BOOL PrefBool(NSString *key, BOOL fallback) {
    id value = IslandPrefs()[key]; return value ? [value boolValue] : fallback;
}
static CGFloat PrefFloat(NSString *key, CGFloat fallback) {
    id value = IslandPrefs()[key]; return value ? [value doubleValue] : fallback;
}

@interface NINotificationView : UIView
@property(nonatomic,strong) UILabel *titleLabel;
@property(nonatomic,strong) UILabel *messageLabel;
@property(nonatomic,strong) UIImageView *iconImageView;
@property(nonatomic,copy) NSString *bundleID;
@end
@implementation NINotificationView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.97];
        self.layer.cornerRadius = 25.0;
        if (@available(iOS 13.0, *)) self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 0.6;
        self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.16].CGColor;
        self.clipsToBounds = YES;
        _iconImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _iconImageView.contentMode = UIViewContentModeScaleAspectFit;
        _iconImageView.layer.cornerRadius = 10;
        _iconImageView.clipsToBounds = YES;
        [self addSubview:_iconImageView];
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.textColor = UIColor.whiteColor;
        _titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        _titleLabel.numberOfLines = 1;
        [self addSubview:_titleLabel];
        _messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _messageLabel.textColor = [UIColor colorWithWhite:0.88 alpha:1];
        _messageLabel.font = [UIFont systemFontOfSize:13];
        _messageLabel.numberOfLines = 2;
        [self addSubview:_messageLabel];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat inset = 13, icon = MIN(PrefFloat(@"iconSize", 38), 48);
    self.iconImageView.frame = CGRectMake(inset, (self.bounds.size.height-icon)/2, icon, icon);
    CGFloat x = CGRectGetMaxX(self.iconImageView.frame) + 10;
    CGFloat width = self.bounds.size.width - x - inset;
    CGFloat titleSize = PrefFloat(@"titleFontSize", 14), bodySize = PrefFloat(@"bodyFontSize", 13);
    self.titleLabel.font = [UIFont systemFontOfSize:titleSize weight:UIFontWeightSemibold];
    self.messageLabel.font = [UIFont systemFontOfSize:bodySize];
    self.titleLabel.frame = CGRectMake(x, 11, width, 19);
    self.messageLabel.frame = CGRectMake(x, 31, width, MAX(20, self.bounds.size.height-37));
}
@end

static UIWindow *gWindow;
static NINotificationView *gCard;
static NSTimer *gDismissTimer;
static NSString *gBundle;
static NSString *gPendingTitle, *gPendingBody;
static BOOL IslandPresentNext(void);
// The Dynamic Island's pill (iPhone 15 Pro Max: 126x37.3 at y=11). The notification
// card unfolds from exactly this rect, so the resting state and the expanded state
// both derive from it instead of from the screen's top edge.
static CGRect IslandPillRect(void) {
    CGSize screen = UIScreen.mainScreen.bounds.size;
    CGFloat width = MIN(126.0, screen.width * 0.32);
    CGFloat height = MAX(34.0, width * (37.0 / 126.0));
    return CGRectMake(round((screen.width - width) / 2.0), 11.0, width, height);
}
static CGRect IslandCardFrame(void) {
    CGSize screen = UIScreen.mainScreen.bounds.size;
    CGRect pill = IslandPillRect();
    CGFloat width = MIN(PrefFloat(@"customWidth", 360), screen.width - 24);
    CGFloat height = MAX(CGRectGetHeight(pill), PrefFloat(@"customHeight", 54));
    // The card's top edge sits on the pill's, so it reads as the island itself
    // expanding downward; the offset setting only nudges that anchor.
    return CGRectMake((screen.width - width) / 2, CGRectGetMinY(pill) + PrefFloat(@"contentVerticalOffset", 0), width, height);
}
static CGAffineTransform IslandCollapsedTransform(void) {
    CGRect pill = IslandPillRect();
    CGFloat width = MAX(1.0, CGRectGetWidth(gCard.bounds));
    CGFloat height = MAX(1.0, CGRectGetHeight(gCard.bounds));
    CGFloat sx = MIN(1.0, CGRectGetWidth(pill) / width);
    CGFloat sy = MIN(1.0, CGRectGetHeight(pill) / height);
    return CGAffineTransformMake(sx, 0, 0, sy,
        CGRectGetMidX(pill) - CGRectGetMidX(gCard.frame),
        CGRectGetMidY(pill) - CGRectGetMidY(gCard.frame));
}
static void IslandDismiss(void) {
    [gDismissTimer invalidate]; gDismissTimer = nil;
    CGAffineTransform collapsed = IslandCollapsedTransform();
    [UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        gWindow.alpha = 0.55;
        gCard.transform = collapsed;
    } completion:^(__unused BOOL done) {
        gWindow.hidden = YES; gWindow = nil; gCard = nil; IslandPresentNext();
    }];
}
static void IslandTimerFire(id target, SEL selector, id timer) {
    (void)target; (void)selector; (void)timer;
    IslandDismiss();
}
static void IslandLaunchApp(id target, SEL selector, id sender) {
    (void)target; (void)selector; (void)sender;
    if (gBundle.length) {
        Class workspaceClass = objc_getClass("LSApplicationWorkspace");
        id workspace = [workspaceClass respondsToSelector:@selector(defaultWorkspace)] ? ((id (*)(id, SEL))objc_msgSend)(workspaceClass, @selector(defaultWorkspace)) : nil;
        SEL open = NSSelectorFromString(@"openApplicationWithBundleID:");
        if ([workspace respondsToSelector:open]) ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, open, gBundle);
    }
    IslandDismiss();
}
static BOOL IslandDisplay(NSString *title, NSString *body, NSString *bundleID) {
    if (!PrefBool(@"enabled", YES) || (!title.length && !body.length)) return NO;
    if (PrefBool(@"disableLandscape", NO) && UIScreen.mainScreen.bounds.size.width > UIScreen.mainScreen.bounds.size.height) return NO;
    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
            if (![candidate isKindOfClass:UIWindowScene.class]) continue;
            if (candidate.activationState == UISceneActivationStateForegroundActive) { scene = (UIWindowScene *)candidate; break; }
            if (!scene && candidate.activationState != UISceneActivationStateUnattached) scene = (UIWindowScene *)candidate;
        }
    }
    // A window built without a window scene never comes on screen, so with no usable
    // scene the caller must fall back to the system banner rather than stay silent.
    if (!scene) return NO;
    gWindow = [[UIWindow alloc] initWithWindowScene:scene];
    gWindow.frame = UIScreen.mainScreen.bounds;
    gWindow.windowLevel = UIWindowLevelStatusBar + 100;
    gWindow.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController = [UIViewController new];
    gWindow.rootViewController.view.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController.view.userInteractionEnabled = YES;
    gCard = [[NINotificationView alloc] initWithFrame:IslandCardFrame()];
    gCard.titleLabel.text = title.length ? title : @"通知";
    gCard.messageLabel.text = body;
    gBundle = [bundleID copy];
    gCard.bundleID = gBundle;
    // SpringBoard's app controller provides the icon without entering another app's container.
    Class appControllerClass = objc_getClass("SBApplicationController");
    SEL sharedSelector = NSSelectorFromString(@"sharedInstance");
    id appController = [appControllerClass respondsToSelector:sharedSelector] ? ((id (*)(id, SEL))objc_msgSend)(appControllerClass, sharedSelector) : nil;
    id app = [appController respondsToSelector:NSSelectorFromString(@"applicationWithBundleIdentifier:")] ? ((id(*)(id,SEL,id))objc_msgSend)(appController, NSSelectorFromString(@"applicationWithBundleIdentifier:"), bundleID) : nil;
    SEL iconSelector = NSSelectorFromString(@"icon");
    id icon = [app respondsToSelector:iconSelector] ? ((id (*)(id, SEL))objc_msgSend)(app, iconSelector) : nil;
    SEL imageSelector = NSSelectorFromString(@"getCGImage");
    CGImageRef iconCG = [icon respondsToSelector:imageSelector] ? ((CGImageRef (*)(id, SEL))objc_msgSend)(icon, imageSelector) : NULL;
    if (iconCG) gCard.iconImageView.image = [UIImage imageWithCGImage:iconCG];
    NSObject *target = [NSObject new];
    SEL tapAction = NSSelectorFromString(@"islandnotify_tap:");
    class_addMethod(NSObject.class, tapAction, (IMP)IslandLaunchApp, "v@:@");
    objc_setAssociatedObject(gCard, tapAction, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:target action:tapAction];
    [gCard addGestureRecognizer:tap];
    [gWindow.rootViewController.view addSubview:gCard];
    gWindow.hidden = NO; gWindow.alpha = 1;
    // Start as the island pill itself, so the card reads as the island unfolding.
    gCard.transform = IslandCollapsedTransform();
    gCard.titleLabel.alpha = 0; gCard.messageLabel.alpha = 0; gCard.iconImageView.alpha = 0;
    [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.2 options:UIViewAnimationOptionCurveEaseOut animations:^{
        gCard.transform = CGAffineTransformIdentity;
    } completion:nil];
    [UIView animateWithDuration:0.24 delay:0.08 options:UIViewAnimationOptionCurveEaseOut animations:^{
        gCard.titleLabel.alpha = 1; gCard.messageLabel.alpha = 1; gCard.iconImageView.alpha = 1;
    } completion:nil];
    // Keep the timer target alive through associated ownership on the window.
    NSObject *timerTarget = [NSObject new];
    SEL timerAction = NSSelectorFromString(@"islandnotify_fire:");
    class_addMethod(NSObject.class, timerAction, (IMP)IslandTimerFire, "v@:@");
    gDismissTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(2, PrefFloat(@"dismissDuration", 5)) target:timerTarget selector:timerAction userInfo:nil repeats:NO];
    objc_setAssociatedObject(gWindow, timerAction, timerTarget, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}
static NSMutableArray *gQueue;
static BOOL IslandPresentNext(void) {
    if (!gQueue.count) return NO;
    NSDictionary *n = gQueue.firstObject; [gQueue removeObjectAtIndex:0];
    BOOL shown = IslandDisplay(n[@"title"] ?: @"通知", n[@"body"] ?: @"", n[@"bundle"] ?: @"");
    if (!shown) [gQueue removeAllObjects];  // never keep a queue we cannot display
    return shown;
}
static id SafeValue(id object, NSString *key) {
    if (!object || !key) return nil;
    @try { return [object valueForKey:key]; } @catch (__unused NSException *e) { return nil; }
}
static BOOL IslandCaptureRequest(id request) {
    if (!PrefBool(@"enabled", YES)) return NO;
    id content = SafeValue(request, @"content");
    NSString *title = SafeValue(content, @"title") ?: SafeValue(request, @"title");
    NSString *body = SafeValue(content, @"body") ?: SafeValue(request, @"message");
    NSString *bundle = SafeValue(request, @"sectionIdentifier") ?: SafeValue(content, @"sectionIdentifier");
    if (![title isKindOfClass:NSString.class]) title = @"通知";
    if (![body isKindOfClass:NSString.class]) body = @"";
    if (![bundle isKindOfClass:NSString.class]) bundle = @"";
    if (!gQueue) gQueue = [NSMutableArray array];
    [gQueue addObject:@{@"title":title, @"body":body, @"bundle":bundle}];
    if (PrefBool(@"playSound", YES)) AudioServicesPlaySystemSound(1007);
    if (gWindow && !gWindow.hidden) return YES;  // a card is already on screen; this one waits its turn
    return IslandPresentNext();
}
static BOOL gBannerDestinationReady;
static void (*OriginalSBPostRequest)(id,SEL,id);
static void HookSBPostRequest(id self, SEL cmd, id request) {
    // Before the banner destination is ready (SpringBoard's startup, when the
    // Notification Center history is restored) or when the tweak is off, let the
    // native banner through. Otherwise replace it with the island card: the
    // Notification Center record is created before this point, so it is kept.
    if (!gBannerDestinationReady || !PrefBool(@"enabled", YES)) {
        if (OriginalSBPostRequest) OriginalSBPostRequest(self, cmd, request);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (IslandCaptureRequest(request)) {
            return;
        }
        // The island card could not be shown (no usable window scene, landscape, or
        // the tweak switched off); never leave the user without a notification, so
        // let the system banner through instead.
        if (OriginalSBPostRequest) OriginalSBPostRequest(self, cmd, request);
    });
}
static void (*OriginalSBSetReady)(id,SEL);
static void HookSBSetReady(id self, SEL cmd) {
    if (OriginalSBSetReady) OriginalSBSetReady(self, cmd);
    gBannerDestinationReady = YES;
}
static void IslandApplyPreferences(void) {
    if (!gWindow || !gCard) return;
    if (!PrefBool(@"enabled", YES) || (PrefBool(@"disableLandscape", NO) && UIScreen.mainScreen.bounds.size.width > UIScreen.mainScreen.bounds.size.height)) {
        IslandDismiss();
        return;
    }
    gCard.frame = IslandCardFrame();
    [gCard setNeedsLayout];
    [gCard layoutIfNeeded];
}
static void RegisterPreferences(void) {
    int token = 0;
    notify_register_dispatch(kPrefsChanged.UTF8String, &token, dispatch_get_main_queue(), ^(__unused int t) {
        IslandApplyPreferences();
    });
    int testToken = 0;
    notify_register_dispatch([@"com.qweasdhxy.islandnotify/test" UTF8String], &testToken, dispatch_get_main_queue(), ^(__unused int t) {
        if (PrefBool(@"enabled", YES)) IslandDisplay(@"测试通知", @"NotifyIsland 浮层预览", @"com.apple.Preferences");
    });
}
__attribute__((constructor)) static void TweakInitialize(void) {
    os_log_with_type(IslandLog(), OS_LOG_TYPE_DEFAULT, "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());
    Class banner = objc_getClass("SBNotificationBannerDestination");
    if (banner) {
        SEL post = NSSelectorFromString(@"postNotificationRequest:");
        SEL ready = NSSelectorFromString(@"_setReadyForNotificationRequests");
        if (class_getInstanceMethod(banner, post)) MSHookMessageEx(banner, post, (IMP)HookSBPostRequest, (IMP *)&OriginalSBPostRequest);
        if (class_getInstanceMethod(banner, ready)) MSHookMessageEx(banner, ready, (IMP)HookSBSetReady, (IMP *)&OriginalSBSetReady);
    }
    // Failsafe: open the gate after the startup window even if the ready callback
    // is not delivered, so new notifications still reach the island.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gBannerDestinationReady = YES;
    });
    RegisterPreferences();
}
