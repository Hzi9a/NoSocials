#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <math.h>

#import "NSRuntime.h"

// Compile-time signature for Swift story-tray VC; no class symbol is referenced.
@interface NoSocialsIGStoryTrayViewController : UIViewController
- (instancetype)initWithInsets:(UIEdgeInsets)insets
                    entryPoint:(NSInteger)entryPoint
               analyticsModule:(id)analyticsModule
                   userSession:(id)userSession
               configureForDSA:(BOOL)configureForDSA
                needsTopPadding:(BOOL)needsTopPadding;
@end

#pragma mark - Surface allowlist

static id IGDirectInboxSurface(void) {
    Class surfaceClass = NSClassFromString(@"IGMainAppSurfaceIntent");
    if (surfaceClass == Nil) {
        return nil;
    }
    SEL sel = NSSelectorFromString(@"directInbox");
    Method method = class_getClassMethod(surfaceClass, sel);
    if (method == NULL) {
        return nil;
    }
    id (*call)(id, SEL) = (id (*)(id, SEL))method_getImplementation(method);
    @try {
        return call((id)surfaceClass, sel);
    } @catch (NSException *e) {
        (void)e;
        return nil;
    }
}

static NSString *IGTabStringForSurface(id surface) {
    if (surface == nil) {
        return nil;
    }
    SEL sel = NSSelectorFromString(@"tabStringFromSurfaceIntent");
    if (![surface respondsToSelector:sel]) {
        return nil;
    }
    @try {
        IMP imp = [surface methodForSelector:sel];
        if (imp == NULL) {
            return nil;
        }
        id (*call)(id, SEL) = (id (*)(id, SEL))imp;
        id result = call(surface, sel);
        return [result isKindOfClass:[NSString class]] ? (NSString *)result : nil;
    } @catch (NSException *e) {
        (void)e;
        return nil;
    }
}

static BOOL IGSurfaceSubtypeIsCreate(id surface) {
    @try {
        id value = [surface valueForKey:@"_subtype"];
        if ([value isKindOfClass:[NSNumber class]]) {
            return [(NSNumber *)value unsignedIntegerValue] == 3;
        }
        if ([value isKindOfClass:[NSString class]]) {
            return [(NSString *)value integerValue] == 3;
        }
    } @catch (NSException *e) {
        (void)e;
    }
    return NO;
}

static BOOL IGIsAllowedSurface(id surface) {
    if (surface == nil) {
        return NO;
    }
    id direct = IGDirectInboxSurface();
    if (direct != nil && surface == direct) {
        return YES;
    }
    NSString *tab = IGTabStringForSurface(surface);
    if (tab.length > 0) {
        NSString *upper = [[tab stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] uppercaseString];
        return [upper isEqualToString:@"DIRECT"] ||
               [upper isEqualToString:@"DIRECT_INBOX"] ||
               [upper isEqualToString:@"CREATE"] ||
               [upper isEqualToString:@"PROFILE"];
    }
    return IGSurfaceSubtypeIsCreate(surface);
}

static id IGAllowedSurfacesFiltered(id surfaces) {
    if (![surfaces isKindOfClass:[NSArray class]]) {
        return surfaces;
    }
    NSArray *array = (NSArray *)surfaces;
    if (array.count == 0) {
        return array;
    }
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:array.count];
    for (id surface in array) {
        if (IGIsAllowedSurface(surface)) {
            [kept addObject:surface];
        }
    }
    if (kept.count == array.count) {
        return array;
    }
    if (kept.count == 0) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSNoSocialsLog(@"[IG] surface filter removed all %lu surfaces; keeping original as safety",
                           (unsigned long)array.count);
        });
        return array;
    }
    return [kept copy];
}

static id IGRedirectedSurface(id surface, BOOL *outShouldCall) {
    if (outShouldCall != NULL) {
        *outShouldCall = YES;
    }
    if (surface == nil || IGIsAllowedSurface(surface)) {
        return surface;
    }
    id direct = IGDirectInboxSurface();
    if (direct == nil) {
        if (outShouldCall != NULL) {
            *outShouldCall = NO;
        }
        return nil;
    }
    return direct;
}

#pragma mark - Tab bar hooks

typedef id (*IGSwipeInitIMP)(id, SEL, id, id, BOOL, id) NS_RETURNS_RETAINED;
static IGSwipeInitIMP sOrigSwipeInit;
static void (*sOrigLayoutTabBar)(id, SEL);
static id (*sOrigButtonForSurface)(id, SEL, id);
static id (*sOrigSurfacesAllowedByFilter)(id, SEL, id);
static id (*sOrigResolvedDefaultInTabSet)(id, SEL);
static id (*sOrigResolvedDefaultClass)(id, SEL, id, id, BOOL, id);
static void (*sOrigSetSelectedAnimated)(id, SEL, id, BOOL);
static void (*sOrigSetSelectedAnimatedIndicator)(id, SEL, id, BOOL, BOOL);
static void (*sOrigSetSelectedAnimatedSkipFeed)(id, SEL, id, BOOL, BOOL);
static void (*sOrigSetSelectedAnimatedSkipFeedIndicator)(id, SEL, id, BOOL, BOOL, BOOL);
static void (*sOrigSetSelectedPrivate)(id, SEL, id, BOOL, BOOL, unsigned long long, BOOL);
static void (*sOrigSetSelectedPrivateIndicator)(id, SEL, id, BOOL, BOOL, unsigned long long, BOOL, BOOL);
static void (*sOrigTabBarViewDidAppear)(id, SEL, BOOL);

static id IGReplacement_SwipeInit(id self, SEL _cmd, id surfaces, id parentViewController,
                                  BOOL haptics, id launcherSet) NS_RETURNS_RETAINED;
static id IGReplacement_SwipeInit(id self, SEL _cmd, id surfaces, id parentViewController,
                                  BOOL haptics, id launcherSet) {
    if (sOrigSwipeInit == NULL) {
        return nil;
    }
    return sOrigSwipeInit(self, _cmd, IGAllowedSurfacesFiltered(surfaces),
                          parentViewController, haptics, launcherSet);
}

static BOOL IGReplacement_BlockScrolling(id self, SEL _cmd, id object) {
    return NO;
}

static Ivar IGFindInstanceVariable(Class cls, const char *name) {
    for (Class current = cls; current != Nil; current = class_getSuperclass(current)) {
        Ivar ivar = class_getInstanceVariable(current, name);
        if (ivar != NULL) {
            return ivar;
        }
    }
    return NULL;
}

static void IGFilterTabBarSurfacesIvar(id self) {
    if (self == nil) {
        return;
    }
    Ivar ivar = IGFindInstanceVariable(object_getClass(self), "_tabBarSurfaces");
    if (ivar == NULL) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSNoSocialsLog(@"[IG] _layoutTabBar: _tabBarSurfaces ivar not found");
        });
        return;
    }
    const char *type = ivar_getTypeEncoding(ivar);
    if (type == NULL || type[0] != '@') {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSNoSocialsLog(@"[IG] _layoutTabBar: _tabBarSurfaces is not an object ivar");
        });
        return;
    }
    id surfaces = object_getIvar(self, ivar);
    if (![surfaces isKindOfClass:[NSArray class]]) {
        return;
    }
    id filtered = IGAllowedSurfacesFiltered(surfaces);
    if (filtered == surfaces) {
        return;
    }
    // Keep the new array alive through an associated object; object_setIvar may
    // write an ivar without taking ownership.
    static char kTabBarSurfacesRetainKey;
    objc_setAssociatedObject(self, &kTabBarSurfacesRetainKey, filtered, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    object_setIvar(self, ivar, filtered);
}

static void IGReplacement_LayoutTabBar(id self, SEL _cmd) {
    IGFilterTabBarSurfacesIvar(self);
    if (sOrigLayoutTabBar != NULL) {
        sOrigLayoutTabBar(self, _cmd);
    }
}

static id IGReplacement_ButtonForSurface(id self, SEL _cmd, id surface) {
    if (sOrigButtonForSurface == NULL) {
        return nil;
    }
    id button = sOrigButtonForSurface(self, _cmd, surface);
    if (button != nil && surface != nil && !IGIsAllowedSurface(surface)) {
        return nil;
    }
    return button;
}

static id IGReplacement_SurfacesAllowedByFilter(id self, SEL _cmd, id surfaces) {
    id result = sOrigSurfacesAllowedByFilter != NULL
                    ? sOrigSurfacesAllowedByFilter(self, _cmd, surfaces)
                    : surfaces;
    return IGAllowedSurfacesFiltered(result);
}

static id IGReplacement_ResolvedDefaultInTabSet(id self, SEL _cmd) {
    id direct = IGDirectInboxSurface();
    if (direct != nil) {
        return direct;
    }
    return sOrigResolvedDefaultInTabSet != NULL ? sOrigResolvedDefaultInTabSet(self, _cmd) : nil;
}

static id IGReplacement_ResolvedDefaultClass(id self, SEL _cmd, id surface, id surfaces,
                                             BOOL usesNative, id fallback) {
    id direct = IGDirectInboxSurface();
    if (direct != nil) {
        return direct;
    }
    return sOrigResolvedDefaultClass != NULL
               ? sOrigResolvedDefaultClass(self, _cmd, surface, surfaces, usesNative, fallback)
               : surface;
}

static void IGReplacement_SetSelectedAnimated(id self, SEL _cmd, id surface, BOOL animated) {
    if (sOrigSetSelectedAnimated == NULL) {
        return;
    }
    BOOL call = YES;
    id target = IGRedirectedSurface(surface, &call);
    if (call) {
        sOrigSetSelectedAnimated(self, _cmd, target, animated);
    }
}

static void IGReplacement_SetSelectedAnimatedIndicator(id self, SEL _cmd, id surface,
                                                       BOOL animated, BOOL animateIndicator) {
    if (sOrigSetSelectedAnimatedIndicator == NULL) {
        return;
    }
    BOOL call = YES;
    id target = IGRedirectedSurface(surface, &call);
    if (call) {
        sOrigSetSelectedAnimatedIndicator(self, _cmd, target, animated, animateIndicator);
    }
}

static void IGReplacement_SetSelectedAnimatedSkipFeed(id self, SEL _cmd, id surface,
                                                      BOOL animated, BOOL skipMainFeedFetch) {
    if (sOrigSetSelectedAnimatedSkipFeed == NULL) {
        return;
    }
    BOOL call = YES;
    id target = IGRedirectedSurface(surface, &call);
    if (call) {
        sOrigSetSelectedAnimatedSkipFeed(self, _cmd, target, animated, skipMainFeedFetch);
    }
}

static void IGReplacement_SetSelectedAnimatedSkipFeedIndicator(id self, SEL _cmd, id surface,
                                                               BOOL animated, BOOL skipMainFeedFetch,
                                                               BOOL animateIndicator) {
    if (sOrigSetSelectedAnimatedSkipFeedIndicator == NULL) {
        return;
    }
    BOOL call = YES;
    id target = IGRedirectedSurface(surface, &call);
    if (call) {
        sOrigSetSelectedAnimatedSkipFeedIndicator(self, _cmd, target, animated,
                                                  skipMainFeedFetch, animateIndicator);
    }
}

static void IGReplacement_SetSelectedPrivate(id self, SEL _cmd, id surface, BOOL isTabBarAction,
                                             BOOL animated, unsigned long long navigationAction,
                                             BOOL skipMainFeedFetch) {
    if (sOrigSetSelectedPrivate == NULL) {
        return;
    }
    BOOL call = YES;
    id target = IGRedirectedSurface(surface, &call);
    if (call) {
        sOrigSetSelectedPrivate(self, _cmd, target, isTabBarAction, animated,
                                navigationAction, skipMainFeedFetch);
    }
}

static void IGReplacement_SetSelectedPrivateIndicator(id self, SEL _cmd, id surface,
                                                      BOOL isTabBarAction, BOOL animated,
                                                      unsigned long long navigationAction,
                                                      BOOL skipMainFeedFetch, BOOL animateIndicator) {
    if (sOrigSetSelectedPrivateIndicator == NULL) {
        return;
    }
    BOOL call = YES;
    id target = IGRedirectedSurface(surface, &call);
    if (call) {
        sOrigSetSelectedPrivateIndicator(self, _cmd, target, isTabBarAction, animated,
                                         navigationAction, skipMainFeedFetch, animateIndicator);
    }
}

static void IGReplacement_HoistedMediaNoop(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}

static id IGCurrentSelectedSurface(id tabBar) {
    SEL sel = NSSelectorFromString(@"selectedTabBarSurface");
    if (tabBar == nil || ![tabBar respondsToSelector:sel]) {
        return nil;
    }
    @try {
        IMP imp = [tabBar methodForSelector:sel];
        if (imp == NULL) {
            return nil;
        }
        id (*call)(id, SEL) = (id (*)(id, SEL))imp;
        return call(tabBar, sel);
    } @catch (NSException *e) {
        (void)e;
        return nil;
    }
}

static BOOL IGSetTabBarSurfaceDirect(id tabBar, id direct) {
    SEL sel = NSSelectorFromString(@"setSelectedTabBarSurface:animated:");
    if (sOrigSetSelectedAnimated != NULL) {
        sOrigSetSelectedAnimated(tabBar, sel, direct, NO);
        return YES;
    }
    if (![tabBar respondsToSelector:sel]) {
        return NO;
    }
    IMP imp = [tabBar methodForSelector:sel];
    if (imp == NULL) {
        return NO;
    }
    void (*call)(id, SEL, id, BOOL) = (void (*)(id, SEL, id, BOOL))imp;
    call(tabBar, sel, direct, NO);
    return YES;
}

// The first cold-launch tab-bar appearance is the only one allowed to force
// Direct inbox; later appearances (including after backgrounding) never retry.
static BOOL sIGColdLaunchAttempted = NO;
static BOOL sIGColdLaunchForced = NO;
static BOOL sIGColdLaunchRecheckScheduled = NO;

static void IGForceDirectSurface(id tabBar, BOOL isRecheck) {
    id direct = IGDirectInboxSurface();
    if (direct == nil) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSNoSocialsLog(@"[IG] cold launch: Direct inbox surface unavailable");
        });
        return;
    }
    id current = IGCurrentSelectedSurface(tabBar);
    if (current == direct) {
        if (!isRecheck) {
            sIGColdLaunchForced = YES;
        }
        return;
    }
    if (!IGSetTabBarSurfaceDirect(tabBar, direct)) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSNoSocialsLog(@"[IG] cold launch: setSelectedTabBarSurface:animated: unavailable");
        });
        return;
    }
    if (isRecheck) {
        NSNoSocialsLog(@"[IG] cold launch re-check restored Direct inbox surface");
        return;
    }
    sIGColdLaunchForced = YES;
    NSNoSocialsLog(@"[IG] cold launch forced Direct inbox surface (first appearance only)");
    if (!sIGColdLaunchRecheckScheduled) {
        sIGColdLaunchRecheckScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (!sIGColdLaunchForced) {
                return;
            }
            id directNow = IGDirectInboxSurface();
            if (directNow == nil) {
                return;
            }
            if (IGCurrentSelectedSurface(tabBar) != directNow) {
                IGForceDirectSurface(tabBar, YES);
            }
        });
    }
}

static void IGForceDirectOnColdLaunch(id tabBar) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            IGForceDirectOnColdLaunch(tabBar);
        });
        return;
    }
    if (sIGColdLaunchAttempted) {
        return;
    }
    sIGColdLaunchAttempted = YES;
    if (tabBar == nil) {
        return;
    }
    IGForceDirectSurface(tabBar, NO);
}

static void IGReplacement_TabBarViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (sOrigTabBarViewDidAppear != NULL) {
        sOrigTabBarViewDidAppear(self, _cmd, animated);
    }
    IGForceDirectOnColdLaunch(self);
}

#pragma mark - Feed suppression and Direct inbox filtering

static NSArray *IGEmptyListObjects(void) {
    static NSArray *empty;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        empty = @[];
    });
    return empty;
}

static id IGReplacement_EmptyListObjects(id self, SEL _cmd, id adapter) {
    return IGEmptyListObjects();
}

static id IGGetTitleIfAvailable(id obj) {
    SEL sel = @selector(title);
    if (obj == nil || ![obj respondsToSelector:sel]) {
        return nil;
    }
    @try {
        IMP imp = [obj methodForSelector:sel];
        if (imp == NULL) {
            return nil;
        }
        id (*call)(id, SEL) = (id (*)(id, SEL))imp;
        return call(obj, sel);
    } @catch (NSException *e) {
        (void)e;
        return nil;
    }
}

static BOOL IGShouldDropDirectInboxObject(id object) {
    if (object == nil) {
        return NO;
    }
    NSString *className = NSStringFromClass(object_getClass(object));
    if (className.length > 0) {
        NSString *lower = [className lowercaseString];
        static NSArray<NSString *> *blocked;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            blocked = @[@"suggested", @"discoverpeople", @"welcomeupsell", @"metaai",
                        @"adsbusiness", @"businessthreadbucket", @"emptystatewelcomecard"];
        });
        for (NSString *needle in blocked) {
            if ([lower containsString:needle]) {
                return YES;
            }
        }
    }
    if ([className isEqualToString:@"IGDirectInboxHeaderCellViewModel"]) {
        id title = IGGetTitleIfAvailable(object);
        if ([title isKindOfClass:[NSString class]]) {
            NSString *normalized = [[(NSString *)title stringByTrimmingCharactersInSet:
                                     [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
            if ([normalized isEqualToString:@"suggestions"] ||
                [normalized hasPrefix:@"accounts to follow"] ||
                [normalized hasPrefix:@"suggested"]) {
                return YES;
            }
        }
    }
    return NO;
}

static id (*sOrigDirectInboxObjects)(id, SEL, id);

static id IGReplacement_DirectInboxObjects(id self, SEL _cmd, id adapter) {
    id original = sOrigDirectInboxObjects != NULL
                      ? sOrigDirectInboxObjects(self, _cmd, adapter)
                      : nil;
    if (![original isKindOfClass:[NSArray class]]) {
        return original != nil ? original : @[];
    }
    NSArray *array = (NSArray *)original;
    if (array.count == 0) {
        return array;
    }
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:array.count];
    for (id object in array) {
        if (!IGShouldDropDirectInboxObject(object)) {
            [kept addObject:object];
        }
    }
    if (kept.count == array.count) {
        return array;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNoSocialsLog(@"[IG] Direct inbox filtering active");
    });
    return [kept copy];
}

#pragma mark - Direct shared-reel chaining

typedef id (*IGSundialDirectThreadInitIMP)(id, SEL,
                                           id, id, id, id, id, id,
                                           unsigned long long, BOOL,
                                           id, id, id, id, id,
                                           BOOL, id, id, BOOL) NS_RETURNS_RETAINED;

static IGSundialDirectThreadInitIMP sOrigSundialDirectThreadInit;

static id IGReplacement_SundialDirectThreadInit(id self, SEL _cmd,
                                                id sundialPool, id userSession,
                                                id mediaIdToChainFrom, id mediaIdToPinOnOpen,
                                                id posts, id threadMessages,
                                                unsigned long long chainingPolicy,
                                                BOOL chainReceivedMediaOnly, id parameters,
                                                id containerModule, id sundialConsumptionAPISessionDeps,
                                                id flashMediaAnnouncer, id videoPlayerManaging,
                                                BOOL initialMediaIsAd, id initialAdId,
                                                id adEligibilityFlagsString,
                                                BOOL isHighAdLoadChainingEnabled) NS_RETURNS_RETAINED;
static id IGReplacement_SundialDirectThreadInit(id self, SEL _cmd,
                                                id sundialPool, id userSession,
                                                id mediaIdToChainFrom, id mediaIdToPinOnOpen,
                                                id posts, id threadMessages,
                                                unsigned long long chainingPolicy,
                                                BOOL chainReceivedMediaOnly, id parameters,
                                                id containerModule, id sundialConsumptionAPISessionDeps,
                                                id flashMediaAnnouncer, id videoPlayerManaging,
                                                BOOL initialMediaIsAd, id initialAdId,
                                                id adEligibilityFlagsString,
                                                BOOL isHighAdLoadChainingEnabled) {
    if (sOrigSundialDirectThreadInit == NULL) {
        return nil;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNoSocialsLog(@"[IG] Direct shared-reel chaining forced received-media-only");
    });
    return sOrigSundialDirectThreadInit(self, _cmd, sundialPool, userSession,
                                        mediaIdToChainFrom, mediaIdToPinOnOpen,
                                        posts, threadMessages, chainingPolicy,
                                        YES, parameters, containerModule,
                                        sundialConsumptionAPISessionDeps, flashMediaAnnouncer,
                                        videoPlayerManaging, initialMediaIsAd, initialAdId,
                                        adEligibilityFlagsString, NO);
}

#pragma mark - Stories tray above Direct inbox

static char kIGStoryTrayKey;
static char kIGStoryTrayWrapperKey;
static char kIGInboxCollectionViewKey;
static char kIGTrayBaseTopInsetKey;
static char kIGTrayBaseIndicatorTopInsetKey;
static char kIGTrayAppliedHeightKey;

static void (*sOrigInboxViewDidAppear)(id, SEL, BOOL);
static void (*sOrigInboxViewDidLayoutSubviews)(id, SEL);

static id IGGetUserSession(id inbox) {
    SEL sel = NSSelectorFromString(@"userSession");
    if (inbox == nil || ![inbox respondsToSelector:sel]) {
        return nil;
    }
    @try {
        IMP imp = [inbox methodForSelector:sel];
        if (imp == NULL) {
            return nil;
        }
        id (*call)(id, SEL) = (id (*)(id, SEL))imp;
        return call(inbox, sel);
    } @catch (NSException *e) {
        (void)e;
        return nil;
    }
}

static UICollectionView *IGBestCollectionView(UIView *root, UIView *skip) {
    if (root == nil) {
        return nil;
    }
    UICollectionView *best = nil;
    for (UIView *subview in root.subviews) {
        if (subview == skip) {
            continue;
        }
        if ([subview isKindOfClass:[UICollectionView class]]) {
            best = (UICollectionView *)subview;
        }
        UICollectionView *candidate = IGBestCollectionView(subview, skip);
        if (candidate != nil) {
            if (best == nil ||
                (candidate.bounds.size.width * candidate.bounds.size.height) >
                    (best.bounds.size.width * best.bounds.size.height)) {
                best = candidate;
            }
        }
    }
    return best;
}

static void IGLogStoryTrayInitFailed(NSString *reason) {
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        seen = [NSMutableSet new];
    });
    NSString *key = reason != nil ? reason : @"unknown";
    BOOL shouldLog = NO;
    @synchronized (seen) {
        if (![seen containsObject:key]) {
            [seen addObject:key];
            shouldLog = YES;
        }
    }
    if (shouldLog) {
        NSNoSocialsLog(@"[IG] story tray init failed: %@", key);
    }
}

static CGFloat IGLayoutStoryTray(id inbox) {
    UIView *wrapper = objc_getAssociatedObject(inbox, &kIGStoryTrayWrapperKey);
    id trayObject = objc_getAssociatedObject(inbox, &kIGStoryTrayKey);
    if (wrapper == nil || trayObject == nil) {
        return 0;
    }
    UIViewController *inboxVC = (UIViewController *)inbox;
    UIView *rootView = inboxVC.view;
    if (rootView == nil) {
        return 0;
    }
    CGFloat width = rootView.bounds.size.width;
    CGFloat top = rootView.safeAreaInsets.top;
    UIViewController *tray = (UIViewController *)trayObject;
    UIView *trayView = nil;
    @try {
        trayView = tray.view;
    } @catch (NSException *e) {
        (void)e;
        trayView = nil;
    }
    CGFloat height = 0;
    if (trayView != nil) {
        @try {
            CGSize fit = [trayView sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
            height = fit.height;
        } @catch (NSException *e) {
            (void)e;
            height = 0;
        }
    }
    if (!(height > 0)) {
        height = 118.0;
    }
    if (height < 96.0) {
        height = 96.0;
    }
    if (height > 140.0) {
        height = 140.0;
    }
    CGRect wrapperFrame = CGRectMake(0, top, width, height);
    if (!CGRectEqualToRect(wrapper.frame, wrapperFrame)) {
        wrapper.frame = wrapperFrame;
    }
    if (trayView != nil && !CGRectEqualToRect(trayView.frame, wrapper.bounds)) {
        trayView.frame = wrapper.bounds;
    }
    if (rootView.subviews.lastObject != wrapper) {
        [rootView bringSubviewToFront:wrapper];
    }

    UICollectionView *collectionView = objc_getAssociatedObject(inbox, &kIGInboxCollectionViewKey);
    if (collectionView != nil) {
        NSNumber *appliedNumber = objc_getAssociatedObject(inbox, &kIGTrayAppliedHeightKey);
        CGFloat appliedHeight = appliedNumber != nil ? appliedNumber.doubleValue : -1.0;
        if (fabs(height - appliedHeight) > 0.01) {
            UIRefreshControl *refreshControl = collectionView.refreshControl;
            if (refreshControl == nil || !refreshControl.isRefreshing) {
                NSNumber *baseNumber = objc_getAssociatedObject(inbox, &kIGTrayBaseTopInsetKey);
                NSNumber *baseIndicatorNumber = objc_getAssociatedObject(inbox, &kIGTrayBaseIndicatorTopInsetKey);
                CGFloat baseTop = baseNumber != nil ? baseNumber.doubleValue : 0;
                CGFloat baseIndicatorTop = baseIndicatorNumber != nil ? baseIndicatorNumber.doubleValue : 0;
                UIEdgeInsets inset = collectionView.contentInset;
                CGFloat desiredTop = baseTop + height;
                CGFloat delta = desiredTop - inset.top;
                if (fabs(delta) > 0.5) {
                    BOOL wasAtTop = (collectionView.contentOffset.y <=
                                     -collectionView.adjustedContentInset.top + 1.0);
                    inset.top = desiredTop;
                    collectionView.contentInset = inset;
                    if (wasAtTop) {
                        CGPoint offset = collectionView.contentOffset;
                        offset.y -= delta;
                        collectionView.contentOffset = offset;
                    }
                }
                UIEdgeInsets indicator = collectionView.verticalScrollIndicatorInsets;
                CGFloat desiredIndicatorTop = baseIndicatorTop + height;
                if (fabs(indicator.top - desiredIndicatorTop) > 0.5) {
                    indicator.top = desiredIndicatorTop;
                    collectionView.verticalScrollIndicatorInsets = indicator;
                }
                objc_setAssociatedObject(inbox, &kIGTrayAppliedHeightKey, @(height),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
    return height;
}

static void IGInstallStoryTrayIfNeeded(id self) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            IGInstallStoryTrayIfNeeded(self);
        });
        return;
    }
    if (![self isKindOfClass:[UIViewController class]]) {
        return;
    }
    UIViewController *inboxVC = (UIViewController *)self;
    if (objc_getAssociatedObject(self, &kIGStoryTrayKey) != nil) {
        return;
    }
    id userSession = IGGetUserSession(self);
    if (userSession == nil) {
        IGLogStoryTrayInitFailed(@"userSession unavailable");
        return;
    }
    Class trayClass = NSClassFromString(@"_TtC19IGPortableStoryTray25IGStoryTrayViewController");
    if (trayClass == Nil) {
        IGLogStoryTrayInitFailed(@"tray class missing");
        return;
    }
    NoSocialsIGStoryTrayViewController *created = nil;
    @try {
        created = [(NoSocialsIGStoryTrayViewController *)[trayClass alloc]
            initWithInsets:UIEdgeInsetsZero
                entryPoint:0
           analyticsModule:@"direct_inbox"
               userSession:userSession
           configureForDSA:NO
            needsTopPadding:NO];
    } @catch (NSException *e) {
        (void)e;
        created = nil;
    }
    if (created == nil) {
        IGLogStoryTrayInitFailed(@"init returned nil");
        return;
    }
    UIViewController *tray = (UIViewController *)created;
    UIView *wrapper = [[UIView alloc] initWithFrame:CGRectZero];
    wrapper.backgroundColor = [UIColor systemBackgroundColor];
    wrapper.clipsToBounds = YES;
    wrapper.autoresizingMask = UIViewAutoresizingNone;

    BOOL began = NO;
    BOOL ended = NO;
    NSString *failureReason = nil;
    @try {
        [inboxVC addChildViewController:tray];
        [tray beginAppearanceTransition:YES animated:NO];
        began = YES;
        UIView *trayView = tray.view;
        if (trayView == nil) {
            failureReason = @"tray view unavailable";
        } else {
            trayView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            trayView.frame = wrapper.bounds;
            [wrapper addSubview:trayView];
            [inboxVC.view addSubview:wrapper];
            [tray didMoveToParentViewController:inboxVC];
            [tray endAppearanceTransition];
            ended = YES;
        }
    } @catch (NSException *e) {
        failureReason = [NSString stringWithFormat:@"embed exception: %@", e.reason];
    }
    if (failureReason != nil) {
        IGLogStoryTrayInitFailed(failureReason);
        if (began && !ended) {
            @try {
                [tray endAppearanceTransition];
            } @catch (NSException *endError) {
                (void)endError;
            }
        }
        @try {
            [wrapper removeFromSuperview];
        } @catch (NSException *removeError) {
            (void)removeError;
        }
        @try {
            if (tray.parentViewController != nil) {
                [tray willMoveToParentViewController:nil];
                [tray removeFromParentViewController];
            }
        } @catch (NSException *detachError) {
            (void)detachError;
        }
        return;
    }

    UICollectionView *collectionView = IGBestCollectionView(inboxVC.view, wrapper);
    objc_setAssociatedObject(self, &kIGStoryTrayKey, tray, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, &kIGStoryTrayWrapperKey, wrapper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (collectionView != nil) {
        objc_setAssociatedObject(self, &kIGInboxCollectionViewKey, collectionView,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &kIGTrayBaseTopInsetKey, @(collectionView.contentInset.top),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, &kIGTrayBaseIndicatorTopInsetKey,
                                 @(collectionView.verticalScrollIndicatorInsets.top),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSNoSocialsLog(@"[IG] inbox collection view not found; stories tray pinned without inset adjustment");
        });
    }
    CGFloat height = IGLayoutStoryTray(self);
    NSNoSocialsLog(@"[IG] story tray embedded above Direct inbox (height=%.1f, collectionView=%@)",
                   height, collectionView != nil ? @"yes" : @"no");
}

static void IGReplacement_InboxViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (sOrigInboxViewDidAppear != NULL) {
        sOrigInboxViewDidAppear(self, _cmd, animated);
    }
    IGInstallStoryTrayIfNeeded(self);
}

static void IGReplacement_InboxViewDidLayoutSubviews(id self, SEL _cmd) {
    if (sOrigInboxViewDidLayoutSubviews != NULL) {
        sOrigInboxViewDidLayoutSubviews(self, _cmd);
    }
    (void)IGLayoutStoryTray(self);
}

#pragma mark - Hook installation

static int sIGHookAttempts;
static int sIGHooksInstalled;

static IMP IGInstallInstance(NSString *className, NSString *selectorName, IMP replacement) {
    sIGHookAttempts++;
    IMP original = NULL;
    if (NSHookInstanceMethod(className, NSSelectorFromString(selectorName), replacement, &original)) {
        sIGHooksInstalled++;
        return original;
    }
    return NULL;
}

static IMP IGInstallClass(NSString *className, NSString *selectorName, IMP replacement) {
    sIGHookAttempts++;
    IMP original = NULL;
    if (NSHookClassMethod(className, NSSelectorFromString(selectorName), replacement, &original)) {
        sIGHooksInstalled++;
        return original;
    }
    return NULL;
}

static void IGInstallSwipeHooks(void) {
    NSString *cls = @"IGTabBarControllerSwipeCoordinator";
    sOrigSwipeInit = (IGSwipeInitIMP)IGInstallInstance(
        cls, @"initWithSurfaces:parentViewController:enableHaptics:launcherSet:",
        (IMP)IGReplacement_SwipeInit);
    IGInstallInstance(cls, @"shouldEnableScrollingForCollectionView:",
                      (IMP)IGReplacement_BlockScrolling);
    IGInstallInstance(cls, @"gestureRecognizerShouldBegin:",
                      (IMP)IGReplacement_BlockScrolling);
}

static void IGInstallTabBarHooks(void) {
    NSString *cls = @"IGTabBarController";
    sOrigLayoutTabBar = (void (*)(id, SEL))IGInstallInstance(
        cls, @"_layoutTabBar", (IMP)IGReplacement_LayoutTabBar);
    sOrigButtonForSurface = (id (*)(id, SEL, id))IGInstallInstance(
        cls, @"_buttonForTabBarSurface:", (IMP)IGReplacement_ButtonForSurface);
    sOrigSurfacesAllowedByFilter = (id (*)(id, SEL, id))IGInstallInstance(
        cls, @"_surfacesAllowedByFilter:", (IMP)IGReplacement_SurfacesAllowedByFilter);
    sOrigResolvedDefaultInTabSet = (id (*)(id, SEL))IGInstallInstance(
        cls, @"_resolvedDefaultSurfaceIntentInTabSet",
        (IMP)IGReplacement_ResolvedDefaultInTabSet);
    sOrigResolvedDefaultClass = (id (*)(id, SEL, id, id, BOOL, id))IGInstallClass(
        cls, @"_resolvedDefaultSurfaceIntent:renderedSurfaces:usesNativeTabBarController:fallbackHomeSurface:",
        (IMP)IGReplacement_ResolvedDefaultClass);
    sOrigSetSelectedAnimated = (void (*)(id, SEL, id, BOOL))IGInstallInstance(
        cls, @"setSelectedTabBarSurface:animated:",
        (IMP)IGReplacement_SetSelectedAnimated);
    sOrigSetSelectedAnimatedIndicator = (void (*)(id, SEL, id, BOOL, BOOL))IGInstallInstance(
        cls, @"setSelectedTabBarSurface:animated:animateIndicator:",
        (IMP)IGReplacement_SetSelectedAnimatedIndicator);
    sOrigSetSelectedAnimatedSkipFeed = (void (*)(id, SEL, id, BOOL, BOOL))IGInstallInstance(
        cls, @"setSelectedTabBarSurface:animated:skipMainFeedFetch:",
        (IMP)IGReplacement_SetSelectedAnimatedSkipFeed);
    sOrigSetSelectedAnimatedSkipFeedIndicator = (void (*)(id, SEL, id, BOOL, BOOL, BOOL))IGInstallInstance(
        cls, @"setSelectedTabBarSurface:animated:skipMainFeedFetch:animateIndicator:",
        (IMP)IGReplacement_SetSelectedAnimatedSkipFeedIndicator);
    sOrigSetSelectedPrivate = (void (*)(id, SEL, id, BOOL, BOOL, unsigned long long, BOOL))IGInstallInstance(
        cls, @"_setSelectedTabBarSurface:isTabBarAction:animated:navigationAction:skipMainFeedFetch:",
        (IMP)IGReplacement_SetSelectedPrivate);
    sOrigSetSelectedPrivateIndicator = (void (*)(id, SEL, id, BOOL, BOOL, unsigned long long, BOOL, BOOL))IGInstallInstance(
        cls, @"_setSelectedTabBarSurface:isTabBarAction:animated:navigationAction:skipMainFeedFetch:animateIndicator:",
        (IMP)IGReplacement_SetSelectedPrivateIndicator);
    IGInstallInstance(cls, @"_setSelectedTabBarSurfaceForHoistedMedia",
                      (IMP)IGReplacement_HoistedMediaNoop);
    sOrigTabBarViewDidAppear = (void (*)(id, SEL, BOOL))IGInstallInstance(
        cls, @"viewDidAppear:", (IMP)IGReplacement_TabBarViewDidAppear);
}

static void IGInstallFeedSuppressionHooks(void) {
    NSArray<NSString *> *classes = @[
        @"IGMainFeedListAdapterDataSource",
        @"_TtC22IGMainFeedSwiftHelpers37IGMainFeedListAdapterDataSource_swift",
        @"IGTempHCImmersiveFeedListAdapterDataSource",
        @"_TtC15IGGenericSearch25IGSearchListKitDataSource",
        @"_TtC28IGExploreViewControllerSwift26IGExploreListKitDataSource",
    ];
    for (NSString *cls in classes) {
        if (IGInstallInstance(cls, @"objectsForListAdapter:", (IMP)IGReplacement_EmptyListObjects) != NULL) {
            NSNoSocialsLog(@"[IG] feed suppression installed: %@", cls);
        }
    }
}

static void IGInstallDirectInboxHooks(void) {
    sOrigDirectInboxObjects = (id (*)(id, SEL, id))IGInstallInstance(
        @"_TtC34IGDirectInboxListAdapterDataSource34IGDirectInboxListAdapterDataSource",
        @"objectsForListAdapter:", (IMP)IGReplacement_DirectInboxObjects);
    if (sOrigDirectInboxObjects != NULL) {
        NSNoSocialsLog(@"[IG] Direct inbox list filter installed");
    }
}

static void IGInstallChainingHook(void) {
    sOrigSundialDirectThreadInit = (IGSundialDirectThreadInitIMP)IGInstallInstance(
        @"IGSundialDirectThreadFeedNetworkSource",
        @"initWithSundialPool:userSession:mediaIdToChainFrom:mediaIdToPinOnOpen:posts:threadMessages:chainingPolicy:chainReceivedMediaOnly:parameters:containerModule:sundialConsumptionAPISessionDeps:flashMediaAnnouncer:videoPlayerManaging:initialMediaIsAd:initialAdId:adEligibilityFlagsString:isHighAdLoadChainingEnabled:",
        (IMP)IGReplacement_SundialDirectThreadInit);
    if (sOrigSundialDirectThreadInit != NULL) {
        NSNoSocialsLog(@"[IG] Direct shared-reel chaining hook installed");
    }
}

static void IGInstallInboxStoryTrayHooks(void) {
    NSString *cls = @"_TtC27IGDirectInboxViewController27IGDirectInboxViewController";
    sOrigInboxViewDidAppear = (void (*)(id, SEL, BOOL))IGInstallInstance(
        cls, @"viewDidAppear:", (IMP)IGReplacement_InboxViewDidAppear);
    sOrigInboxViewDidLayoutSubviews = (void (*)(id, SEL))IGInstallInstance(
        cls, @"viewDidLayoutSubviews", (IMP)IGReplacement_InboxViewDidLayoutSubviews);
    if (sOrigInboxViewDidAppear != NULL || sOrigInboxViewDidLayoutSubviews != NULL) {
        NSNoSocialsLog(@"[IG] Direct inbox story-tray hooks installed");
    }
}

static void IGInstallAllHooks(void) {
    sIGHookAttempts = 0;
    sIGHooksInstalled = 0;
    @try {
        IGInstallSwipeHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[IG] swipe hook install exception: %@", e.reason);
    }
    @try {
        IGInstallTabBarHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[IG] tab bar hook install exception: %@", e.reason);
    }
    @try {
        IGInstallFeedSuppressionHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[IG] feed suppression hook install exception: %@", e.reason);
    }
    @try {
        IGInstallDirectInboxHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[IG] Direct inbox hook install exception: %@", e.reason);
    }
    @try {
        IGInstallChainingHook();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[IG] chaining hook install exception: %@", e.reason);
    }
    @try {
        IGInstallInboxStoryTrayHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[IG] story tray hook install exception: %@", e.reason);
    }
    NSNoSocialsLog(@"[IG] hook installation complete: %d/%d installed",
                   sIGHooksInstalled, sIGHookAttempts);
}

__attribute__((constructor))
static void NoSocialsInstagramInit(void) {
    NSRunAfterLaunch(^{
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            IGInstallAllHooks();
        });
    });
}
