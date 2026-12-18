#import "NSRuntime.h"

#import <UIKit/UIKit.h>

static void NSLogMissingHook(NSString *className, NSString *selectorName, BOOL isClassMethod) {
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        seen = [NSMutableSet new];
    });
    NSString *key = [NSString stringWithFormat:@"%d|%@|%@", isClassMethod, className, selectorName];
    @synchronized (seen) {
        if ([seen containsObject:key]) {
            return;
        }
        [seen addObject:key];
    }
    NSNoSocialsLog(@"hook skipped: %c[%@ %@] not found",
                   isClassMethod ? '+' : '-', className, selectorName);
}

BOOL NSHookMethod(Class cls, BOOL isClassMethod, SEL selector, IMP replacement, IMP *outOriginal) {
    if (outOriginal != NULL) {
        *outOriginal = NULL;
    }
    if (cls == Nil || selector == NULL || replacement == NULL) {
        NSNoSocialsLog(@"hook skipped: invalid arguments (class=%@ selector=%@)",
                       cls != Nil ? NSStringFromClass(cls) : @"(null)",
                       selector != NULL ? NSStringFromSelector(selector) : @"(null)");
        return NO;
    }

    // Resolve on the target class/metaclass only: class_getInstanceMethod walks
    // the superclass chain, so an inherited selector must be added as an
    // override to the target before replacing it, or method_setImplementation
    // would mutate the superclass's Method.
    Class target = isClassMethod ? object_getClass(cls) : cls;
    Method method = class_getInstanceMethod(target, selector);
    if (method == NULL) {
        NSLogMissingHook(NSStringFromClass(cls), NSStringFromSelector(selector), isClassMethod);
        return NO;
    }

    IMP previous = method_getImplementation(method);
    if (class_addMethod(target, selector, previous, method_getTypeEncoding(method))) {
        method = class_getInstanceMethod(target, selector);
    }
    IMP old = method_setImplementation(method, replacement);
    if (outOriginal != NULL) {
        *outOriginal = old;
    }
    return YES;
}

static BOOL NSHookNamedMethod(NSString *className, BOOL isClassMethod, SEL selector,
                              IMP replacement, IMP *outOriginal) {
    if (outOriginal != NULL) {
        *outOriginal = NULL;
    }
    if (className == nil || selector == NULL || replacement == NULL) {
        NSNoSocialsLog(@"hook skipped: invalid arguments (class=%@ selector=%@)",
                       className ?: @"(null)",
                       selector != NULL ? NSStringFromSelector(selector) : @"(null)");
        return NO;
    }

    Class cls = NSClassFromString(className);
    if (cls == Nil) {
        NSLogMissingHook(className, NSStringFromSelector(selector), isClassMethod);
        return NO;
    }
    return NSHookMethod(cls, isClassMethod, selector, replacement, outOriginal);
}

BOOL NSHookInstanceMethod(NSString *className, SEL selector, IMP replacement, IMP *outOriginal) {
    return NSHookNamedMethod(className, NO, selector, replacement, outOriginal);
}

BOOL NSHookClassMethod(NSString *className, SEL selector, IMP replacement, IMP *outOriginal) {
    return NSHookNamedMethod(className, YES, selector, replacement, outOriginal);
}

static NSObject *sLaunchLock;
static NSMutableArray<dispatch_block_t> *sLaunchBlocks;
static id sLaunchObserver;
static BOOL sLaunchFired;
static dispatch_once_t sLaunchSetupOnce;

// Always called on the main queue (notification queue or dispatch_after queue).
static void NSFireLaunchBlocks(void) {
    NSArray<dispatch_block_t> *blocks;
    @synchronized (sLaunchLock) {
        if (sLaunchFired) {
            return;
        }
        sLaunchFired = YES;
        blocks = [sLaunchBlocks copy];
        [sLaunchBlocks removeAllObjects];
    }
    if (sLaunchObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:sLaunchObserver];
        sLaunchObserver = nil;
    }
    for (dispatch_block_t block in blocks) {
        block();
    }
}

void NSRunAfterLaunch(dispatch_block_t block) {
    if (block == nil) {
        return;
    }
    dispatch_block_t copied = [block copy];

    dispatch_once(&sLaunchSetupOnce, ^{
        sLaunchLock = [NSObject new];
        sLaunchBlocks = [NSMutableArray new];
        sLaunchObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        NSFireLaunchBlocks();
                    }];
        // Fallback when the notification already fired before this dylib loaded.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                           NSFireLaunchBlocks();
                       });
    });

    BOOL runNow = NO;
    @synchronized (sLaunchLock) {
        if (sLaunchFired) {
            runNow = YES;
        } else {
            [sLaunchBlocks addObject:copied];
        }
    }
    if (runNow) {
        if ([NSThread isMainThread]) {
            copied();
        } else {
            dispatch_async(dispatch_get_main_queue(), copied);
        }
    }
}
