#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>

#import "NSRuntime.h"

#pragma mark - Tab type filtering helpers

// Verified TikTok tab itemType values: Homepage=0, Discover=1, Shoot=2,
// Inbox=3, Profile=4, Friends=6, Mall=7. Keep only Shoot, Inbox and Profile.
static BOOL TTKIsAllowedTabType(NSInteger type) {
    return type == 2 || type == 3 || type == 4;
}

static void TTKLogOnce(NSString *key, NSString *message) {
    if (key == nil || message == nil) {
        return;
    }
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        seen = [NSMutableSet new];
    });
    BOOL shouldLog = NO;
    @synchronized (seen) {
        if (![seen containsObject:key]) {
            [seen addObject:key];
            shouldLog = YES;
        }
    }
    if (shouldLog) {
        NSNoSocialsLog(@"[TTK] %@", message);
    }
}

static void TTKLogBlockedSelection(NSString *source, NSInteger type) {
    NSString *key = [NSString stringWithFormat:@"blocked|%@|%ld", source, (long)type];
    NSString *message = [NSString stringWithFormat:@"blocked %@ for disallowed tab type %ld",
                         source, (long)type];
    TTKLogOnce(key, message);
}

static BOOL TTKIsIntegerReturnEncoding(const char *encoding) {
    if (encoding == NULL || encoding[0] == '\0') {
        return NO;
    }
    switch (encoding[0]) {
        case 'c':
        case 'i':
        case 's':
        case 'l':
        case 'q':
        case 'C':
        case 'I':
        case 'S':
        case 'L':
        case 'Q':
            return YES;
        default:
            return NO;
    }
}

// Reads a tab type from an NSNumber, an integer-returning `type` method, or
// KVC (`type`, `buttonType`, `itemType`). Returns NSNotFound when unknown.
static NSInteger TTKTypeOfObject(id object) {
    if (object == nil) {
        return NSNotFound;
    }
    @try {
        if ([object isKindOfClass:[NSNumber class]]) {
            return [(NSNumber *)object integerValue];
        }
        SEL typeSelector = NSSelectorFromString(@"type");
        if ([object respondsToSelector:typeSelector]) {
            Method method = class_getInstanceMethod(object_getClass(object), typeSelector);
            if (method != NULL &&
                method_getNumberOfArguments(method) == 2 &&
                TTKIsIntegerReturnEncoding(method_getTypeEncoding(method))) {
                IMP imp = method_getImplementation(method);
                if (imp != NULL) {
                    NSInteger (*call)(id, SEL) = (NSInteger (*)(id, SEL))imp;
                    return call(object, typeSelector);
                }
            }
        }
        NSArray<NSString *> *keys = @[@"type", @"buttonType", @"itemType"];
        for (NSString *key in keys) {
            id value = nil;
            @try {
                value = [object valueForKey:key];
            } @catch (NSException *e) {
                (void)e;
                value = nil;
            }
            if ([value isKindOfClass:[NSNumber class]]) {
                return [(NSNumber *)value integerValue];
            }
            if ([value isKindOfClass:[NSString class]]) {
                NSString *string = (NSString *)value;
                NSScanner *scanner = [NSScanner scannerWithString:string];
                NSInteger parsed = 0;
                if ([scanner scanInteger:&parsed] && scanner.isAtEnd) {
                    return parsed;
                }
            }
        }
    } @catch (NSException *e) {
        (void)e;
        return NSNotFound;
    }
    return NSNotFound;
}

// Filters an array of tab types/buttons to allowed types. Unknown items are
// kept (and logged once) rather than risking removal of a misdetected tab;
// if filtering removes everything from a non-empty array, the original is
// returned as a safety fallback. Non-array input is returned unchanged.
static id TTKFilterTabItems(id input, NSString *logContext) {
    if (![input isKindOfClass:[NSArray class]]) {
        return input;
    }
    NSArray *array = (NSArray *)input;
    if (array.count == 0) {
        return array;
    }
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:array.count];
    for (id item in array) {
        NSInteger type = TTKTypeOfObject(item);
        if (type == NSNotFound) {
            NSString *message = [NSString stringWithFormat:
                @"%@: keeping tab item with unknown type (class=%@)",
                logContext, NSStringFromClass([item class])];
            TTKLogOnce(@"unknown-tab-type", message);
            [kept addObject:item];
            continue;
        }
        if (TTKIsAllowedTabType(type)) {
            [kept addObject:item];
        }
    }
    if (kept.count == array.count) {
        return array;
    }
    if (kept.count == 0) {
        NSString *message = [NSString stringWithFormat:
            @"%@: filter removed all %lu items; keeping original as safety",
            logContext, (unsigned long)array.count];
        TTKLogOnce([@"filter-all|" stringByAppendingString:logContext], message);
        return array;
    }
    NSString *message = [NSString stringWithFormat:
        @"%@: tab filtering active (%lu -> %lu items)",
        logContext, (unsigned long)array.count, (unsigned long)kept.count];
    TTKLogOnce([@"filter-active|" stringByAppendingString:logContext], message);
    return [kept copy];
}

static id TTKFilterTypeArray(id types) {
    return TTKFilterTabItems(types, @"tabBarButtonTypes");
}

static id TTKFilterButtons(id buttons) {
    return TTKFilterTabItems(buttons, @"tab buttons");
}

static id TTKCallObjectGetter(id object, NSString *selectorName) {
    if (object == nil || selectorName.length == 0) {
        return nil;
    }
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) {
        return nil;
    }
    @try {
        IMP imp = [object methodForSelector:selector];
        if (imp == NULL) {
            return nil;
        }
        id (*call)(id, SEL) = (id (*)(id, SEL))imp;
        return call(object, selector);
    } @catch (NSException *e) {
        (void)e;
        return nil;
    }
}

#pragma mark - Cold-launch Inbox selection

static __weak id sTTKManager;
static BOOL sTTKLaunchSelectionAttempted = NO;

static id TTKFindSelectTabResponder(id controller) {
    SEL selector = NSSelectorFromString(@"selectTabWithType:");
    id manager = sTTKManager;
    if (manager != nil && [manager respondsToSelector:selector]) {
        return manager;
    }
    if (controller != nil) {
        id dataSource = TTKCallObjectGetter(controller, @"dataSource");
        if (dataSource != nil && [dataSource respondsToSelector:selector]) {
            return dataSource;
        }
        id customDelegate = TTKCallObjectGetter(controller, @"customDelegate");
        if (customDelegate != nil && [customDelegate respondsToSelector:selector]) {
            return customDelegate;
        }
        if ([controller respondsToSelector:selector]) {
            return controller;
        }
    }
    return nil;
}

static BOOL TTKSelectInboxOnResponder(id responder) {
    SEL selector = NSSelectorFromString(@"selectTabWithType:");
    if (responder == nil || ![responder respondsToSelector:selector]) {
        return NO;
    }
    @try {
        IMP imp = [responder methodForSelector:selector];
        if (imp == NULL) {
            return NO;
        }
        void (*call)(id, SEL, NSInteger) = (void (*)(id, SEL, NSInteger))imp;
        call(responder, selector, 3);
        return YES;
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[TTK] cold launch selectTabWithType: exception: %@", e.reason);
        return NO;
    }
}

static void TTKAttemptInboxSelection(id controller, NSInteger tryIndex) {
    id responder = TTKFindSelectTabResponder(controller);
    if (responder != nil) {
        if (TTKSelectInboxOnResponder(responder)) {
            NSNoSocialsLog(@"[TTK] cold launch selected Inbox tab (first launch only, try %ld)",
                           (long)(tryIndex + 1));
        }
        return;
    }
    if (tryIndex == 0) {
        NSNoSocialsLog(@"[TTK] cold launch: no selectTabWithType: responder yet; retrying once in 0.4s");
        __weak id weakController = controller;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            TTKAttemptInboxSelection(weakController, 1);
        });
        return;
    }
    NSNoSocialsLog(@"[TTK] cold launch: no selectTabWithType: responder; giving up");
}

// Only the first cold-launch appearance may force Inbox. The flag is set
// before any attempt and never reset, so later appearances and background
// returns never force a tab change.
static void TTKForceInboxOnLaunchIfNeeded(id controller) {
    if (![NSThread isMainThread]) {
        __weak id weakController = controller;
        dispatch_async(dispatch_get_main_queue(), ^{
            TTKForceInboxOnLaunchIfNeeded(weakController);
        });
        return;
    }
    if (sTTKLaunchSelectionAttempted) {
        return;
    }
    sTTKLaunchSelectionAttempted = YES;
    TTKAttemptInboxSelection(controller, 0);
}

#pragma mark - Tab bar controller hooks

static void (*sOrigControllerReloadButtons)(id, SEL, id);
static void (*sOrigControllerReloadButtonsForce)(id, SEL, id, BOOL, BOOL);
static id (*sOrigControllerButtonForType)(id, SEL, NSInteger);
static void (*sOrigControllerSetSelectedType)(id, SEL, NSInteger);
static void (*sOrigControllerUpdateSelectedType)(id, SEL, NSInteger);
static void (*sOrigControllerViewDidAppear)(id, SEL, BOOL);

static void TTKReplacement_ControllerReloadButtons(id self, SEL _cmd, id buttons) {
    if (sOrigControllerReloadButtons == NULL) {
        return;
    }
    sOrigControllerReloadButtons(self, _cmd, TTKFilterButtons(buttons));
}

static void TTKReplacement_ControllerReloadButtonsForce(id self, SEL _cmd, id buttons,
                                                        BOOL forceBackToRoot,
                                                        BOOL forceBackToFeed) {
    if (sOrigControllerReloadButtonsForce == NULL) {
        return;
    }
    sOrigControllerReloadButtonsForce(self, _cmd, TTKFilterButtons(buttons),
                                      forceBackToRoot, forceBackToFeed);
}

static id TTKReplacement_ControllerButtonForType(id self, SEL _cmd, NSInteger type) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarController buttonForType:", type);
        return nil;
    }
    if (sOrigControllerButtonForType == NULL) {
        return nil;
    }
    return sOrigControllerButtonForType(self, _cmd, type);
}

static void TTKReplacement_ControllerSetSelectedType(id self, SEL _cmd, NSInteger type) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarController setSelectedButtonType:", type);
        return;
    }
    if (sOrigControllerSetSelectedType != NULL) {
        sOrigControllerSetSelectedType(self, _cmd, type);
    }
}

static void TTKReplacement_ControllerUpdateSelectedType(id self, SEL _cmd, NSInteger type) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarController updateSelectedButtonType:", type);
        return;
    }
    if (sOrigControllerUpdateSelectedType != NULL) {
        sOrigControllerUpdateSelectedType(self, _cmd, type);
    }
}

static void TTKReplacement_ControllerViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (sOrigControllerViewDidAppear != NULL) {
        sOrigControllerViewDidAppear(self, _cmd, animated);
    }
    TTKForceInboxOnLaunchIfNeeded(self);
}

#pragma mark - Tab bar manager hooks

static id (*sOrigManagerTabBarButtonTypes)(id, SEL);
static id (*sOrigManagerButtonForType)(id, SEL, NSInteger);
static void (*sOrigManagerSelectTabWithType)(id, SEL, NSInteger);
static BOOL (*sOrigManagerShouldSelect)(id, SEL, NSInteger, NSInteger, BOOL);
// Verified binary type encoding: v36@0:8q16q24B32 (returns void).
static void (*sOrigManagerTrySelect)(id, SEL, NSInteger, NSInteger, BOOL);
static void (*sOrigManagerDidSelect)(id, SEL, NSInteger, NSInteger, BOOL);
static void (*sOrigManagerTabButtonDidClick)(id, SEL, id, BOOL);
static void (*sOrigManagerDidSetupTabBar)(id, SEL, id, id);

static id TTKReplacement_ManagerTabBarButtonTypes(id self, SEL _cmd) {
    if (sOrigManagerTabBarButtonTypes == NULL) {
        return @[];
    }
    id original = sOrigManagerTabBarButtonTypes(self, _cmd);
    if (![original isKindOfClass:[NSArray class]]) {
        return original != nil ? original : @[];
    }
    return TTKFilterTypeArray(original);
}

static id TTKReplacement_ManagerButtonForType(id self, SEL _cmd, NSInteger type) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarManager buttonForType:", type);
        return nil;
    }
    if (sOrigManagerButtonForType == NULL) {
        return nil;
    }
    return sOrigManagerButtonForType(self, _cmd, type);
}

static void TTKReplacement_ManagerSelectTabWithType(id self, SEL _cmd, NSInteger type) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarManager selectTabWithType:", type);
        return;
    }
    if (sOrigManagerSelectTabWithType != NULL) {
        sOrigManagerSelectTabWithType(self, _cmd, type);
    }
}

static BOOL TTKReplacement_ManagerShouldSelect(id self, SEL _cmd, NSInteger type,
                                              NSInteger previousType, BOOL isByTap) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarManager shouldSelectButtonWithType:", type);
        return NO;
    }
    if (sOrigManagerShouldSelect == NULL) {
        return NO;
    }
    return sOrigManagerShouldSelect(self, _cmd, type, previousType, isByTap);
}

static void TTKReplacement_ManagerTrySelect(id self, SEL _cmd, NSInteger type,
                                            NSInteger previousType, BOOL isByTap) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarManager trySelectButtonWithType:", type);
        return;
    }
    if (sOrigManagerTrySelect != NULL) {
        sOrigManagerTrySelect(self, _cmd, type, previousType, isByTap);
    }
}

static void TTKReplacement_ManagerDidSelect(id self, SEL _cmd, NSInteger type,
                                            NSInteger previousType, BOOL isByTap) {
    if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarManager didSelectButtonWithType:", type);
        return;
    }
    if (sOrigManagerDidSelect != NULL) {
        sOrigManagerDidSelect(self, _cmd, type, previousType, isByTap);
    }
}

static void TTKReplacement_ManagerTabButtonDidClick(id self, SEL _cmd, id button, BOOL isBySlide) {
    NSInteger type = TTKTypeOfObject(button);
    if (type == NSNotFound) {
        NSString *message = [NSString stringWithFormat:
            @"tabButtonDidClick: unknown button type (class=%@); passing through",
            button != nil ? NSStringFromClass([button class]) : @"nil"];
        TTKLogOnce(@"unknown-tab-click", message);
    } else if (!TTKIsAllowedTabType(type)) {
        TTKLogBlockedSelection(@"TTKTabBarManager tabButtonDidClick:", type);
        return;
    }
    if (sOrigManagerTabButtonDidClick != NULL) {
        sOrigManagerTabButtonDidClick(self, _cmd, button, isBySlide);
    }
}

static void TTKReplacement_ManagerDidSetupTabBar(id self, SEL _cmd, id bar, id tabBar) {
    if (sOrigManagerDidSetupTabBar != NULL) {
        sOrigManagerDidSetupTabBar(self, _cmd, bar, tabBar);
    }
    sTTKManager = self;
    TTKForceInboxOnLaunchIfNeeded(self);
}

#pragma mark - Tab bar service hooks

static id (*sOrigServiceTabBarButtonTypes)(id, SEL);

static id TTKReplacement_ServiceTabBarButtonTypes(id self, SEL _cmd) {
    if (sOrigServiceTabBarButtonTypes == NULL) {
        return @[];
    }
    id original = sOrigServiceTabBarButtonTypes(self, _cmd);
    if (![original isKindOfClass:[NSArray class]]) {
        return original != nil ? original : @[];
    }
    return TTKFilterTypeArray(original);
}

#pragma mark - Tab bar configuration hooks

static NSInteger TTKReplacement_ConfigInitialTab(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return 3;
}

static NSInteger TTKReplacement_ConfigDefaultInitialTab(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return 3;
}

#pragma mark - Shared/DM video chaining blocks

static void TTKReplacement_BlockScrollToNextVideo(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}

static BOOL TTKReplacement_BlockSelectNextItem(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NO;
}

static void TTKReplacement_BlockOnAwemeToNextVideoObjectID(id self, SEL _cmd, id objectID) {
    (void)self;
    (void)_cmd;
    (void)objectID;
}

#pragma mark - Hook installation

static int sTTKHookAttempts;
static int sTTKHooksInstalled;

static IMP TTKInstallInstance(NSString *className, NSString *selectorName, IMP replacement) {
    sTTKHookAttempts++;
    IMP original = NULL;
    if (NSHookInstanceMethod(className, NSSelectorFromString(selectorName), replacement, &original)) {
        sTTKHooksInstalled++;
        return original;
    }
    return NULL;
}

static void TTKInstallControllerHooks(void) {
    NSString *cls = @"TTKTabBarController";
    sOrigControllerReloadButtons = (void (*)(id, SEL, id))TTKInstallInstance(
        cls, @"reloadWithButtons:", (IMP)TTKReplacement_ControllerReloadButtons);
    sOrigControllerReloadButtonsForce = (void (*)(id, SEL, id, BOOL, BOOL))TTKInstallInstance(
        cls, @"reloadWithButtons:forceBackToRoot:forceBackToFeed:",
        (IMP)TTKReplacement_ControllerReloadButtonsForce);
    sOrigControllerButtonForType = (id (*)(id, SEL, NSInteger))TTKInstallInstance(
        cls, @"buttonForType:", (IMP)TTKReplacement_ControllerButtonForType);
    sOrigControllerSetSelectedType = (void (*)(id, SEL, NSInteger))TTKInstallInstance(
        cls, @"setSelectedButtonType:", (IMP)TTKReplacement_ControllerSetSelectedType);
    sOrigControllerUpdateSelectedType = (void (*)(id, SEL, NSInteger))TTKInstallInstance(
        cls, @"updateSelectedButtonType:", (IMP)TTKReplacement_ControllerUpdateSelectedType);
    sOrigControllerViewDidAppear = (void (*)(id, SEL, BOOL))TTKInstallInstance(
        cls, @"viewDidAppear:", (IMP)TTKReplacement_ControllerViewDidAppear);
}

static void TTKInstallManagerHooks(void) {
    NSString *cls = @"TTKTabBarManager";
    sOrigManagerTabBarButtonTypes = (id (*)(id, SEL))TTKInstallInstance(
        cls, @"tabBarButtonTypes", (IMP)TTKReplacement_ManagerTabBarButtonTypes);
    sOrigManagerButtonForType = (id (*)(id, SEL, NSInteger))TTKInstallInstance(
        cls, @"buttonForType:", (IMP)TTKReplacement_ManagerButtonForType);
    sOrigManagerSelectTabWithType = (void (*)(id, SEL, NSInteger))TTKInstallInstance(
        cls, @"selectTabWithType:", (IMP)TTKReplacement_ManagerSelectTabWithType);
    sOrigManagerShouldSelect = (BOOL (*)(id, SEL, NSInteger, NSInteger, BOOL))TTKInstallInstance(
        cls, @"shouldSelectButtonWithType:previousSelectType:isByTap:",
        (IMP)TTKReplacement_ManagerShouldSelect);
    sOrigManagerTrySelect = (void (*)(id, SEL, NSInteger, NSInteger, BOOL))TTKInstallInstance(
        cls, @"trySelectButtonWithType:previousSelectType:isByTap:",
        (IMP)TTKReplacement_ManagerTrySelect);
    sOrigManagerDidSelect = (void (*)(id, SEL, NSInteger, NSInteger, BOOL))TTKInstallInstance(
        cls, @"didSelectButtonWithType:previousSelectType:isByTap:",
        (IMP)TTKReplacement_ManagerDidSelect);
    sOrigManagerTabButtonDidClick = (void (*)(id, SEL, id, BOOL))TTKInstallInstance(
        cls, @"tabButtonDidClick:isBySlide:", (IMP)TTKReplacement_ManagerTabButtonDidClick);
    sOrigManagerDidSetupTabBar = (void (*)(id, SEL, id, id))TTKInstallInstance(
        cls, @"didSetupTabBar:tabBar:", (IMP)TTKReplacement_ManagerDidSetupTabBar);
}

static void TTKInstallServiceHooks(void) {
    sOrigServiceTabBarButtonTypes = (id (*)(id, SEL))TTKInstallInstance(
        @"TikTokTabBarModuleService", @"tabBarButtonTypes",
        (IMP)TTKReplacement_ServiceTabBarButtonTypes);
}

static void TTKInstallConfigHooks(void) {
    NSString *cls = @"_TtC16TikTokTabBarImpl21TTKTabBarConfigration";
    TTKInstallInstance(cls, @"initialTab", (IMP)TTKReplacement_ConfigInitialTab);
    TTKInstallInstance(cls, @"defaultInitialTab", (IMP)TTKReplacement_ConfigDefaultInitialTab);
}

static void TTKInstallChainingHooks(void) {
    if (TTKInstallInstance(@"AWENewAwemeDetailTableViewController", @"scrollToNextVideo",
                           (IMP)TTKReplacement_BlockScrollToNextVideo) != NULL) {
        NSNoSocialsLog(@"[TTK] chaining block installed: -[AWENewAwemeDetailTableViewController scrollToNextVideo]");
    }
    if (TTKInstallInstance(@"AWENewAwemeDetailTableViewController", @"selectNextItem",
                           (IMP)TTKReplacement_BlockSelectNextItem) != NULL) {
        NSNoSocialsLog(@"[TTK] chaining block installed: -[AWENewAwemeDetailTableViewController selectNextItem]");
    }
    if (TTKInstallInstance(@"AWENewFeedTableViewController", @"scrollToNextVideo",
                           (IMP)TTKReplacement_BlockScrollToNextVideo) != NULL) {
        NSNoSocialsLog(@"[TTK] chaining block installed: -[AWENewFeedTableViewController scrollToNextVideo]");
    }
    if (TTKInstallInstance(@"AWEFeedContainerViewController", @"_onAwemeToNextVideoWithObjectID:",
                           (IMP)TTKReplacement_BlockOnAwemeToNextVideoObjectID) != NULL) {
        NSNoSocialsLog(@"[TTK] chaining block installed: -[AWEFeedContainerViewController _onAwemeToNextVideoWithObjectID:]");
    }
}

static void TTKInstallAllHooks(int attempt) {
    sTTKHookAttempts = 0;
    sTTKHooksInstalled = 0;
    @try {
        TTKInstallControllerHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[TTK] tab bar controller hook install exception: %@", e.reason);
    }
    @try {
        TTKInstallManagerHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[TTK] tab bar manager hook install exception: %@", e.reason);
    }
    @try {
        TTKInstallServiceHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[TTK] tab bar service hook install exception: %@", e.reason);
    }
    @try {
        TTKInstallConfigHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[TTK] tab bar config hook install exception: %@", e.reason);
    }
    @try {
        TTKInstallChainingHooks();
    } @catch (NSException *e) {
        NSNoSocialsLog(@"[TTK] chaining hook install exception: %@", e.reason);
    }
    NSNoSocialsLog(@"[TTK] install complete: %d/%d hooks installed (attempt %d)",
                   sTTKHooksInstalled, sTTKHookAttempts, attempt);
}

static void TTKInstallWhenReady(int attempt) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            TTKInstallWhenReady(attempt);
        });
        return;
    }
    Class managerClass = NSClassFromString(@"TTKTabBarManager");
    Class controllerClass = NSClassFromString(@"TTKTabBarController");
    if (managerClass == Nil || controllerClass == Nil) {
        NSNoSocialsLog(@"[TTK] install attempt %d: MusicallyCore classes not ready (TTKTabBarManager=%@, TTKTabBarController=%@)",
                       attempt,
                       managerClass != Nil ? @"yes" : @"no",
                       controllerClass != Nil ? @"yes" : @"no");
        if (attempt < 4) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                TTKInstallWhenReady(attempt + 1);
            });
        } else {
            NSNoSocialsLog(@"[TTK] install: required classes still missing after attempt %d; giving up",
                           attempt);
        }
        return;
    }
    NSNoSocialsLog(@"[TTK] install: MusicallyCore classes ready on attempt %d", attempt);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TTKInstallAllHooks(attempt);
    });
}

__attribute__((constructor))
static void NoSocialsTikTokInit(void) {
    NSRunAfterLaunch(^{
        TTKInstallWhenReady(0);
    });
}
