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
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:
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
static void IslandPresentNext(void);
static CGAffineTransform IslandCollapsedTransform(void) {
    CGFloat width = MAX(1.0, CGRectGetWidth(gCard.bounds));
    CGFloat height = MAX(1.0, CGRectGetHeight(gCard.bounds));
    CGFloat sx = MIN(1.0, 126.0 / width);
    CGFloat sy = MIN(1.0, 38.0 / height);
    // Anchor the compact state at the Dynamic Island's top-center capsule.
    return CGAffineTransformMake(sx, 0, 0, sy, 0, -12);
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
static void IslandDisplay(NSString *title, NSString *body, NSString *bundleID) {
    if (!PrefBool(@"enabled", YES) || (!title.length && !body.length)) return;
    if (PrefBool(@"disableLandscape", NO) && UIScreen.mainScreen.bounds.size.width > UIScreen.mainScreen.bounds.size.height) return;
    CGFloat width = MIN(PrefFloat(@"customWidth", 360), UIScreen.mainScreen.bounds.size.width - 24);
    CGFloat height = PrefFloat(@"customHeight", 78);
    CGFloat y = 10 + PrefFloat(@"contentVerticalOffset", 0);
    UIWindowScene *scene = nil;
    if (@available(iOS 13.0, *)) for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes)
        if ([candidate isKindOfClass:UIWindowScene.class] && candidate.activationState == UISceneActivationStateForegroundActive) { scene = (UIWindowScene *)candidate; break; }
    gWindow = scene ? [[UIWindow alloc] initWithWindowScene:scene] : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    gWindow.frame = UIScreen.mainScreen.bounds;
    gWindow.windowLevel = UIWindowLevelStatusBar + 100;
    gWindow.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController = [UIViewController new];
    gWindow.rootViewController.view.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController.view.userInteractionEnabled = YES;
    gCard = [[NINotificationView alloc] initWithFrame:CGRectMake((UIScreen.mainScreen.bounds.size.width-width)/2, y, width, height)];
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
    gCard.transform = IslandCollapsedTransform();
    [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.66 initialSpringVelocity:0.35 options:UIViewAnimationOptionCurveEaseOut animations:^{
        gCard.transform = CGAffineTransformIdentity;
    } completion:nil];
    // Keep the timer target alive through associated ownership on the window.
    NSObject *timerTarget = [NSObject new];
    SEL timerAction = NSSelectorFromString(@"islandnotify_fire:");
    class_addMethod(NSObject.class, timerAction, (IMP)IslandTimerFire, "v@:@");
    gDismissTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(2, PrefFloat(@"dismissDuration", 5)) target:timerTarget selector:timerAction userInfo:nil repeats:NO];
    objc_setAssociatedObject(gWindow, timerAction, timerTarget, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static NSMutableArray *gQueue;
static void IslandPresentNext(void) {
    if (!gQueue.count) return;
    NSDictionary *n = gQueue.firstObject; [gQueue removeObjectAtIndex:0];
    IslandDisplay(n[@"title"] ?: @"通知", n[@"body"] ?: @"", n[@"bundle"] ?: @"");
}
static id SafeValue(id object, NSString *key) {
    if (!object || !key) return nil;
    @try { return [object valueForKey:key]; } @catch (__unused NSException *e) { return nil; }
}
static void IslandCaptureRequest(id request) {
    if (!PrefBool(@"enabled", YES)) return;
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
    if (!gWindow || gWindow.hidden) IslandPresentNext();
}
static void (*OriginalPostRequest)(id,SEL,id);
static void HookPostRequest(id self, SEL cmd, id request) { if (OriginalPostRequest) OriginalPostRequest(self,cmd,request); dispatch_async(dispatch_get_main_queue(), ^{ IslandCaptureRequest(request); }); }
static void (*OriginalPostWithRequest)(id,SEL,id);
static void HookPostWithRequest(id self, SEL cmd, id request) { if (OriginalPostWithRequest) OriginalPostWithRequest(self,cmd,request); dispatch_async(dispatch_get_main_queue(), ^{ IslandCaptureRequest(request); }); }
static void RegisterPreferences(void) {
    int token = 0;
    notify_register_dispatch(kPrefsChanged.UTF8String, &token, dispatch_get_main_queue(), ^(__unused int t) {
        if (!PrefBool(@"enabled", YES) && gWindow) IslandDismiss();
    });
    int testToken = 0;
    notify_register_dispatch([@"com.qweasdhxy.islandnotify/test" UTF8String], &testToken, dispatch_get_main_queue(), ^(__unused int t) {
        if (PrefBool(@"enabled", YES)) IslandDisplay(@"测试通知", @"NotifyIsland 浮层预览", @"com.apple.Preferences");
    });
}
__attribute__((constructor)) static void TweakInitialize(void) {
    os_log_with_type(IslandLog(), OS_LOG_TYPE_DEFAULT, "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());
    Class dispatcher = objc_getClass("NCNotificationDispatcher");
    if (dispatcher) {
        SEL a = NSSelectorFromString(@"postNotificationRequest:");
        SEL b = NSSelectorFromString(@"postNotificationWithRequest:");
        if (class_getInstanceMethod(dispatcher,a)) MSHookMessageEx(dispatcher,a,(IMP)HookPostRequest,(IMP *)&OriginalPostRequest);
        if (class_getInstanceMethod(dispatcher,b)) MSHookMessageEx(dispatcher,b,(IMP)HookPostWithRequest,(IMP *)&OriginalPostWithRequest);
    }
    RegisterPreferences();
}
