#import <Foundation/Foundation.h>
#import <stdlib.h>
#import "NSRuntime.h"

@interface NoSocialsSmokeParent : NSObject
- (NSString *)value;
+ (NSString *)kind;
@end

@implementation NoSocialsSmokeParent
- (NSString *)value { return @"parent"; }
+ (NSString *)kind { return @"parent-kind"; }
@end

@interface NoSocialsSmokeSibling : NoSocialsSmokeParent
@end
@implementation NoSocialsSmokeSibling
@end

@interface NoSocialsSmokeChild : NoSocialsSmokeParent
@end
@implementation NoSocialsSmokeChild
@end

@interface NoSocialsSmokeDirect : NoSocialsSmokeParent
@end
@implementation NoSocialsSmokeDirect
- (NSString *)value { return @"direct"; }
@end

@interface NoSocialsSmokeClassChild : NoSocialsSmokeParent
@end
@implementation NoSocialsSmokeClassChild
@end

static void SmokeRequire(BOOL condition, NSString *message) {
    if (!condition) {
        NSNoSocialsLog(@"smoke self-check FAILED: %@", message);
        abort();
    }
}

static NSString *(*sInheritedValueOriginal)(id, SEL);
static NSString *SmokeInheritedValueReplacement(id self, SEL _cmd) {
    return [sInheritedValueOriginal(self, _cmd) stringByAppendingString:@"+inherited-hook"];
}

static NSString *(*sDirectFirstOriginal)(id, SEL);
static NSString *SmokeDirectFirstReplacement(id self, SEL _cmd) {
    return [sDirectFirstOriginal(self, _cmd) stringByAppendingString:@"+first"];
}

static NSString *(*sDirectSecondOriginal)(id, SEL);
static NSString *SmokeDirectSecondReplacement(id self, SEL _cmd) {
    return [sDirectSecondOriginal(self, _cmd) stringByAppendingString:@"+second"];
}

static NSString *(*sClassKindOriginal)(id, SEL);
static NSString *SmokeClassKindReplacement(id self, SEL _cmd) {
    return [sClassKindOriginal(self, _cmd) stringByAppendingString:@"+class-hook"];
}

// Constructor references every shared runtime entry point and runs the
// regression self-check when the dylib is loaded by an ObjC runtime.
__attribute__((constructor))
static void NoSocialsSmokeInit(void) {
    Method parentValueMethod = class_getInstanceMethod([NoSocialsSmokeParent class], @selector(value));
    Method parentKindMethod = class_getClassMethod([NoSocialsSmokeParent class], @selector(kind));
    Method directValueMethod = class_getInstanceMethod([NoSocialsSmokeDirect class], @selector(value));
    SmokeRequire(parentValueMethod != NULL && parentKindMethod != NULL && directValueMethod != NULL,
                 @"test methods exist");
    IMP parentValueIMP = method_getImplementation(parentValueMethod);
    IMP parentKindIMP = method_getImplementation(parentKindMethod);
    IMP directValueIMP = method_getImplementation(directValueMethod);

    NoSocialsSmokeParent *parent = [NoSocialsSmokeParent new];
    NoSocialsSmokeSibling *sibling = [NoSocialsSmokeSibling new];
    NoSocialsSmokeChild *child = [NoSocialsSmokeChild new];
    NoSocialsSmokeDirect *direct = [NoSocialsSmokeDirect new];

    // Inherited instance method: override is added to Child only.
    IMP inheritedOriginal = NULL;
    BOOL inheritedHooked = NSHookInstanceMethod(@"NoSocialsSmokeChild", @selector(value),
                                                (IMP)SmokeInheritedValueReplacement, &inheritedOriginal);
    SmokeRequire(inheritedHooked, @"inherited instance hook installed");
    SmokeRequire(inheritedOriginal == parentValueIMP, @"inherited hook original is superclass IMP");
    sInheritedValueOriginal = (NSString *(*)(id, SEL))inheritedOriginal;
    SmokeRequire([[parent value] isEqualToString:@"parent"], @"superclass instance unchanged");
    SmokeRequire([[sibling value] isEqualToString:@"parent"], @"sibling instance unchanged");
    SmokeRequire([[child value] isEqualToString:@"parent+inherited-hook"],
                 @"subclass instance uses replacement and chains to superclass IMP");
    SmokeRequire(method_getImplementation(parentValueMethod) == parentValueIMP,
                 @"superclass Method IMP unchanged after inherited hook");

    // Direct instance method, then repeated hooking on the same selector.
    IMP firstOriginal = NULL;
    BOOL firstHooked = NSHookInstanceMethod(@"NoSocialsSmokeDirect", @selector(value),
                                            (IMP)SmokeDirectFirstReplacement, &firstOriginal);
    SmokeRequire(firstHooked, @"direct instance hook installed");
    SmokeRequire(firstOriginal == directValueIMP, @"direct hook original is target prior IMP");
    sDirectFirstOriginal = (NSString *(*)(id, SEL))firstOriginal;
    SmokeRequire([[direct value] isEqualToString:@"direct+first"],
                 @"direct replacement chains to prior target IMP");
    SmokeRequire([[parent value] isEqualToString:@"parent"],
                 @"superclass unchanged after direct subclass hook");

    IMP secondOriginal = NULL;
    BOOL secondHooked = NSHookInstanceMethod(@"NoSocialsSmokeDirect", @selector(value),
                                             (IMP)SmokeDirectSecondReplacement, &secondOriginal);
    SmokeRequire(secondHooked, @"second hook on same selector installed");
    SmokeRequire(secondOriginal == (IMP)SmokeDirectFirstReplacement,
                 @"second hook original is first replacement IMP");
    sDirectSecondOriginal = (NSString *(*)(id, SEL))secondOriginal;
    SmokeRequire([[direct value] isEqualToString:@"direct+first+second"],
                 @"repeated hook chains through both replacements");

    // Inherited class method: override is added to the subclass metaclass only.
    IMP classKindOriginal = NULL;
    BOOL classKindHooked = NSHookClassMethod(@"NoSocialsSmokeClassChild", @selector(kind),
                                             (IMP)SmokeClassKindReplacement, &classKindOriginal);
    SmokeRequire(classKindHooked, @"inherited class method hook installed");
    SmokeRequire(classKindOriginal == parentKindIMP,
                 @"inherited class hook original is superclass class-method IMP");
    sClassKindOriginal = (NSString *(*)(id, SEL))classKindOriginal;
    SmokeRequire([[NoSocialsSmokeParent kind] isEqualToString:@"parent-kind"],
                 @"superclass class method unchanged");
    SmokeRequire([[NoSocialsSmokeSibling kind] isEqualToString:@"parent-kind"],
                 @"sibling class method unchanged");
    SmokeRequire([[NoSocialsSmokeClassChild kind] isEqualToString:@"parent-kind+class-hook"],
                 @"subclass class method uses replacement and chains");
    SmokeRequire(method_getImplementation(parentKindMethod) == parentKindIMP,
                 @"superclass metaclass Method IMP unchanged after inherited class hook");

    // Missing selector on an existing class and missing class are rejected.
    SEL missingSelector = NSSelectorFromString(@"noSuchSmokeSelector");
    IMP missingSelectorOriginal = (IMP)1;
    BOOL missingSelectorHooked = NSHookInstanceMethod(@"NoSocialsSmokeParent", missingSelector,
                                                       (IMP)SmokeInheritedValueReplacement,
                                                       &missingSelectorOriginal);
    SmokeRequire(!missingSelectorHooked, @"missing selector hook rejected");
    SmokeRequire(missingSelectorOriginal == NULL, @"missing selector sets outOriginal to NULL");
    SmokeRequire(![parent respondsToSelector:missingSelector], @"missing selector not added to class");

    IMP missingClassOriginal = (IMP)1;
    BOOL missingClassHooked = NSHookInstanceMethod(@"NoSocialsSmokeMissingClass",
                                                   NSSelectorFromString(@"nope"),
                                                   (IMP)SmokeInheritedValueReplacement,
                                                   &missingClassOriginal);
    SmokeRequire(!missingClassHooked, @"missing class hook rejected");
    SmokeRequire(missingClassOriginal == NULL, @"missing class sets outOriginal to NULL");

    NSNoSocialsLog(@"smoke self-check PASSED");
    NSRunAfterLaunch(^{
        NSNoSocialsLog(@"smoke launch callback ran");
    });
}
