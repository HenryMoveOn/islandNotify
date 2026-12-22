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
@property(nonatomic,strong) UILabel *timeLabel;
@property(nonatomic,strong) UIImageView *iconImageView;
@property(nonatomic,copy) NSString *bundleID;
@end
@implementation NINotificationView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.blackColor;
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
        _timeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _timeLabel.textColor = [UIColor colorWithWhite:0.62 alpha:1];
        _timeLabel.font = [UIFont systemFontOfSize:11];
        _timeLabel.textAlignment = NSTextAlignmentRight;
        _timeLabel.numberOfLines = 1;
        [self addSubview:_timeLabel];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat inset = 13;
    CGFloat icon = MIN(PrefFloat(@"iconSize", 38), 48);
    CGFloat height = self.bounds.size.height;
    CGFloat right = self.bounds.size.width - inset;

    self.iconImageView.frame = CGRectMake(inset, (height - icon) / 2, icon, icon);
    CGFloat x = CGRectGetMaxX(self.iconImageView.frame) + 10;

    CGFloat titleSize = PrefFloat(@"titleFontSize", 14), bodySize = PrefFloat(@"bodyFontSize", 13);
    self.titleLabel.font = [UIFont systemFontOfSize:titleSize weight:UIFontWeightSemibold];
    self.messageLabel.font = [UIFont systemFontOfSize:bodySize];

    // The three content blocks move independently: each offset setting shifts only
    // its own line, so the title, the body and the time can be aligned by eye.
    NSString *time = self.timeLabel.text;
    CGFloat timeWidth = 0;
    if (time.length) {
        [self.timeLabel sizeToFit];
        timeWidth = MIN(CGRectGetWidth(self.timeLabel.bounds), 64);
        self.timeLabel.hidden = NO;
        self.timeLabel.frame = CGRectMake(right - timeWidth,
            8 + PrefFloat(@"timeVerticalOffset", 0),
            timeWidth, MAX(13, self.timeLabel.font.lineHeight));
        timeWidth += 6;
    } else {
        self.timeLabel.hidden = YES;
    }

    CGFloat titleY = 9 + PrefFloat(@"titleVerticalOffset", 0);
    CGFloat bodyY = 30 + PrefFloat(@"bodyVerticalOffset", 0);
    self.titleLabel.frame = CGRectMake(x, titleY, MAX(20, right - x - timeWidth), ceil(titleSize * 1.35));
    CGFloat bodyBottom = height - 7;
    self.messageLabel.frame = CGRectMake(x, bodyY, MAX(20, right - x), MAX(16, bodyBottom - bodyY));
}
@end

static UIWindow *gWindow;
static NINotificationView *gCard;
static NSTimer *gDismissTimer;
static NSString *gBundle;
// A full-screen window would otherwise swallow every touch for as long as the card
// is up, which is what made the whole screen feel frozen. Only the card's own area
// takes the touch; everywhere else this returns nil and the event falls through to
// the app's window below.
@interface NIPassthroughWindow : UIWindow
@end
@implementation NIPassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit && (hit == gCard || [hit isDescendantOfView:gCard])) return hit;
    return nil;
}
@end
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
    // expanding downward.
    return CGRectMake((screen.width - width) / 2, CGRectGetMinY(pill), width, height);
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
static void IslandSwipeDismiss(id target, SEL selector, id sender) {
    (void)target; (void)selector; (void)sender;
    IslandDismiss();
}
static void IslandLaunchApp(id target, SEL selector, id sender) {
    (void)target; (void)selector; (void)sender;
    NSString *bundle = [gBundle copy];
    IslandDismiss();
    if (!bundle.length) return;
    // Opening an app is a synchronous LaunchServices call that can take seconds;
    // doing it on the main queue froze SpringBoard until it returned. Run it on a
    // background queue so the dismiss animation and the rest of the UI stay live.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        Class workspaceClass = objc_getClass("LSApplicationWorkspace");
        id workspace = [workspaceClass respondsToSelector:@selector(defaultWorkspace)] ? ((id (*)(id, SEL))objc_msgSend)(workspaceClass, @selector(defaultWorkspace)) : nil;
        SEL open = NSSelectorFromString(@"openApplicationWithBundleID:");
        if ([workspace respondsToSelector:open]) ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, open, bundle);
    });
}
// The App Store icon of the notifying app. Every route here is a SpringBoard-side
// lookup; the plain SBApplicationController one silently yields nothing on iOS 17,
// so the other two are tried before giving up on the placeholder.
// -[SBApplication icon] answers nil on iOS 17, so the icon comes from the routes that
// do work: UIKit's private bundle-icon renderer, then the icon data LaunchServices
// keeps for the app (that one arrives as a dispatch data object, not an NSData).
static NSData *IslandBytesFromIconData(id blob) {
    if ([blob isKindOfClass:NSData.class]) return blob;
    if (!blob) return nil;
    const void *buffer = NULL; size_t size = 0;
    dispatch_data_t mapped = dispatch_data_create_map((dispatch_data_t)blob, &buffer, &size);
    if (!mapped || !buffer || !size) return nil;
    return [NSData dataWithBytes:buffer length:size];
}
static UIImage *IslandIconImage(NSString *bundleID) {
    if (!bundleID.length) return nil;
    SEL renderSelector = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:renderSelector]) {
        UIImage *image = ((id (*)(id, SEL, id, NSUInteger, CGFloat))objc_msgSend)(UIImage.class, renderSelector, bundleID, (NSUInteger)0, 3.0);
        if (image) return image;
    }
    Class proxyClass = objc_getClass("LSApplicationProxy");
    SEL proxySelector = NSSelectorFromString(@"applicationProxyForIdentifier:");
    id proxy = [proxyClass respondsToSelector:proxySelector] ? ((id (*)(id,SEL,id))objc_msgSend)(proxyClass, proxySelector, bundleID) : nil;
    SEL dataSelector = NSSelectorFromString(@"iconDataForVariant:");
    if ([proxy respondsToSelector:dataSelector]) {
        for (NSNumber *variant in @[@1, @0, @2]) {
            id blob = ((id (*)(id,SEL,NSInteger))objc_msgSend)(proxy, dataSelector, variant.integerValue);
            NSData *bytes = IslandBytesFromIconData(blob);
            UIImage *image = bytes.length ? [UIImage imageWithData:bytes] : nil;
            if (image) return image;
        }
    }
    return nil;
}
static NSString *IslandTimeText(NSDate *date) {
    // Relative to now, the way the system banner shows a fresh notification.
    if (!date) date = [NSDate date];
    NSTimeInterval age = -[date timeIntervalSinceNow];
    if (age >= 0 && age < 60) return @"现在";
    return [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle];
}
static BOOL IslandDisplay(NSString *title, NSString *body, NSString *bundleID, NSString *time) {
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
    gWindow = [[NIPassthroughWindow alloc] initWithWindowScene:scene];
    gWindow.frame = UIScreen.mainScreen.bounds;
    gWindow.windowLevel = UIWindowLevelStatusBar + 100;
    gWindow.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController = [UIViewController new];
    gWindow.rootViewController.view.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController.view.userInteractionEnabled = YES;
    gCard = [[NINotificationView alloc] initWithFrame:IslandCardFrame()];
    gCard.titleLabel.text = title.length ? title : @"通知";
    gCard.messageLabel.text = body;
    gCard.timeLabel.text = time;
    gBundle = [bundleID copy];
    gCard.bundleID = gBundle;
    gCard.iconImageView.image = IslandIconImage(bundleID);
    NSObject *target = [NSObject new];
    SEL tapAction = NSSelectorFromString(@"islandnotify_tap:");
    class_addMethod(NSObject.class, tapAction, (IMP)IslandLaunchApp, "v@:@");
    objc_setAssociatedObject(gCard, tapAction, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:target action:tapAction];
    [gCard addGestureRecognizer:tap];
    // Swiping up inside the banner folds it back into the island at once, the same
    // as letting the timer run out, instead of waiting out the rest of the banner.
    NSObject *swipeTarget = [NSObject new];
    SEL swipeAction = NSSelectorFromString(@"islandnotify_swipe:");
    class_addMethod(NSObject.class, swipeAction, (IMP)IslandSwipeDismiss, "v@:@");
    objc_setAssociatedObject(gWindow, swipeAction, swipeTarget, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:swipeTarget action:swipeAction];
    swipe.direction = UISwipeGestureRecognizerDirectionUp;
    [gCard addGestureRecognizer:swipe];
    [gWindow.rootViewController.view addSubview:gCard];
    gWindow.hidden = NO; gWindow.alpha = 1;
    // Start as the island pill itself, so the card reads as the island unfolding.
    gCard.transform = IslandCollapsedTransform();
    gCard.titleLabel.alpha = 0; gCard.messageLabel.alpha = 0; gCard.timeLabel.alpha = 0; gCard.iconImageView.alpha = 0;
    [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.2 options:UIViewAnimationOptionCurveEaseOut animations:^{
        gCard.transform = CGAffineTransformIdentity;
    } completion:nil];
    [UIView animateWithDuration:0.24 delay:0.08 options:UIViewAnimationOptionCurveEaseOut animations:^{
        gCard.titleLabel.alpha = 1; gCard.messageLabel.alpha = 1; gCard.timeLabel.alpha = 1; gCard.iconImageView.alpha = 1;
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
    BOOL shown = IslandDisplay(n[@"title"] ?: @"通知", n[@"body"] ?: @"", n[@"bundle"] ?: @"", n[@"time"]);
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
    NSString *body = SafeValue(content, @"message") ?: SafeValue(content, @"body") ?: SafeValue(request, @"message");
    NSString *bundle = SafeValue(request, @"sectionIdentifier") ?: SafeValue(content, @"sectionIdentifier");
    NSDate *date = SafeValue(request, @"timestamp");
    if (![title isKindOfClass:NSString.class]) title = @"通知";
    if (![body isKindOfClass:NSString.class]) body = @"";
    if (![bundle isKindOfClass:NSString.class]) bundle = @"";
    if (![date isKindOfClass:NSDate.class]) date = [NSDate date];
    if (!gQueue) gQueue = [NSMutableArray array];
    [gQueue addObject:@{@"title":title, @"body":body, @"bundle":bundle, @"time":IslandTimeText(date)}];
    if (PrefBool(@"playSound", YES)) AudioServicesPlaySystemSound(1007);
    if (gWindow && !gWindow.hidden) return YES;  // a card is already on screen; this one waits its turn
    return IslandPresentNext();
}
static BOOL gBannerDestinationReady;
static void (*OriginalSBPostRequest)(id,SEL,id);
static void (*OriginalQueuePost)(id,SEL,id);

static void HookQueuePost(id self, SEL cmd, id request) {
    if (!gBannerDestinationReady || !PrefBool(@"enabled", YES)) {
        if (OriginalQueuePost) OriginalQueuePost(self, cmd, request);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (IslandCaptureRequest(request)) return;
        // Keep the native alert as a fallback when the island has no usable
        // SpringBoard scene or the current orientation is disabled.
        if (OriginalQueuePost) OriginalQueuePost(self, cmd, request);
    });
}
static void INPublishDidPresent(id destination, id request) {
    SEL sel = NSSelectorFromString(@"_publishDidPresentBannerForNotificationRequest:");
    if (!request || ![destination respondsToSelector:sel]) return;
    @try { ((void(*)(id,SEL,id))objc_msgSend)(destination, sel, request); }
    @catch (__unused NSException *e) {}
}
static void INPublishDidDismiss(id destination, id request) {
    id delegate = SafeValue(destination, @"delegate");
    SEL sel = NSSelectorFromString(@"destination:didDismissNotificationRequest:");
    if (!delegate || ![delegate respondsToSelector:sel]) return;
    @try { ((void(*)(id,SEL,id,id))objc_msgSend)(delegate, sel, destination, request); }
    @catch (__unused NSException *e) {}
}
static void HookSBPostRequest(id self, SEL cmd, id request) {
    // This is only the fallback path for notifications that could not be
    // captured at NCNotificationAlertQueue's entry point.
    if (!gBannerDestinationReady || !PrefBool(@"enabled", YES)) {
        if (OriginalSBPostRequest) OriginalSBPostRequest(self, cmd, request);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (IslandCaptureRequest(request)) {
            INPublishDidPresent(self, request);
            INPublishDidDismiss(self, request);
            return;
        }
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
        if (PrefBool(@"enabled", YES)) IslandDisplay(@"测试通知", @"NotifyIsland 浮层预览", @"com.apple.Preferences", @"现在");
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
    Class alertQueue = objc_getClass("NCNotificationAlertQueue");
    if (alertQueue) {
        SEL qpost = NSSelectorFromString(@"postNotificationRequest:");
        if (class_getInstanceMethod(alertQueue, qpost)) MSHookMessageEx(alertQueue, qpost, (IMP)HookQueuePost, (IMP *)&OriginalQueuePost);
    }
    // Failsafe: open the gate after the startup window even if the ready callback
    // is not delivered, so new notifications still reach the island.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gBannerDestinationReady = YES;
    });
    RegisterPreferences();
}
