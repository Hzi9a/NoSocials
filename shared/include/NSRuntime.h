#ifndef NS_RUNTIME_H
#define NS_RUNTIME_H

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

/// Logs through NSLog with the shared "[NoSocials]" prefix.
#define NSNoSocialsLog(fmt, ...) NSLog((@"[NoSocials] " fmt), ##__VA_ARGS__)

/// Replaces the implementation of `selector` on `cls` (or on its metaclass
/// when `isClassMethod` is YES) using the Objective-C runtime only.
///
/// The replacement is installed on the target class/metaclass only. If the
/// selector is inherited, an override is added to the target with the
/// superclass IMP and then replaced, leaving the superclass and unrelated
/// subclasses untouched.
///
/// @param outOriginal Optional; receives the IMP that was replaced so the
///        replacement can chain to it: the superclass IMP when a new override
///        was added, or the target's prior IMP when it already implemented the
///        selector directly. Set to NULL on failure.
/// @return YES if the method was found and replaced; NO if the class,
///         selector or method is missing. Missing methods are logged once per
///         target and never crash.
///
/// Hooking the same selector again replaces the previous replacement and
/// returns that replacement as the new original. Guard each hook site so it
/// runs once (for example with dispatch_once or a static flag).
BOOL NSHookMethod(Class _Nullable cls,
                  BOOL isClassMethod,
                  SEL selector,
                  IMP replacement,
                  IMP _Nullable * _Nullable outOriginal);

/// Convenience wrappers around NSHookMethod that resolve `className` with
/// NSClassFromString. Missing classes are logged once and return NO.
BOOL NSHookInstanceMethod(NSString *className,
                          SEL selector,
                          IMP replacement,
                          IMP _Nullable * _Nullable outOriginal);
BOOL NSHookClassMethod(NSString *className,
                       SEL selector,
                       IMP replacement,
                       IMP _Nullable * _Nullable outOriginal);

/// Runs `block` on the main thread exactly once, after
/// UIApplicationDidFinishLaunchingNotification or after a roughly 2 second
/// fallback timer, whichever happens first. If the launch already fired,
/// later blocks run on the main thread immediately. Intended for lazy hook
/// installation (e.g. TikTok's dylib loads in the small launcher before
/// MusicallyCore exists).
void NSRunAfterLaunch(dispatch_block_t block);

NS_ASSUME_NONNULL_END

#endif /* NS_RUNTIME_H */
