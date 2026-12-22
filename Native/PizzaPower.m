// SPDX-License-Identifier: MPL-2.0
// Local build only. No entitlements, background service, configuration file writes,
// power switching or raw hardware access. Always query the device's own limits.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <math.h>
#import <IOKit/ps/IOPSKeys.h>
#import <objc/runtime.h>
#import "PizzaSignals.h"
#include <sys/stat.h>
#include <unistd.h>

@protocol ManualChargeClient <NSObject>
- (instancetype)initWithClientName:(NSString *)name;
- (NSArray *)availableChargeLimitsWithError:(NSError **)error;
- (unsigned char)getMCLLimitWithError:(NSError **)error;
- (BOOL)setMCLLimit:(unsigned char)limit error:(NSError **)error;
@end

static id<ManualChargeClient> client(void) {
    if (!dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI",
                RTLD_LAZY | RTLD_LOCAL)) return nil;
    Class c = NSClassFromString(@"PowerUISmartChargeClient");
    if (!c) return nil;
    SEL methods[] = {@selector(initWithClientName:), @selector(availableChargeLimitsWithError:),
                     @selector(getMCLLimitWithError:), @selector(setMCLLimit:error:)};
    const char *types[] = {"@24@0:8@16", "@24@0:8^@16", "C24@0:8^@16", "B28@0:8C16^@20"};
    for (size_t i=0; i<4; ++i) {
        Method m = class_getInstanceMethod(c, methods[i]);
        if (!m || strcmp(method_getTypeEncoding(m), types[i]) != 0) return nil;
    }
    return [(id<ManualChargeClient>)[c alloc] initWithClientName:@"Pizza"];
}

// The older 40/45 settings can only be read or restored to 80.
static NSArray<NSNumber *> *writableTrialLevels(void) {
    return @[@50,@55,@60,@65,@70,@75];
}
static NSArray<NSNumber *> *trialLevels(void) {
    return [@[@40,@45] arrayByAddingObjectsFromArray:writableTrialLevels()];
}
static NSArray<NSNumber *> *standardLevels(void) {
    return @[@80,@85,@90,@95,@100];
}
static BOOL numeric(id n) {
    return [n isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)n) != CFBooleanGetTypeID();
}
static BOOL permitted(id n, BOOL trial) {
    return numeric(n) && ([standardLevels() containsObject:n] || (trial && [trialLevels() containsObject:n]));
}

// Only the separate, interactive session executable can request sub-80 limits.
static NSNumber *argument(const char *s) {
    for (NSNumber *value in [standardLevels() arrayByAddingObjectsFromArray:trialLevels()])
        if (strcmp(s, value.stringValue.UTF8String)==0) return value;
    return nil;
}

int PizzaUserReady(void) {
    struct stat console;
    return geteuid()!=0 && geteuid()==getuid() &&
           !stat("/dev/console",&console) && console.st_uid==getuid();
}

static int run(int argc, const char *argv[]) {
    BOOL reading = argc==2 && !strcmp(argv[1],"read");
    BOOL descent = argc == 4 && !strcmp(argv[1],"trial-descent");
    BOOL changing = descent || (argc==4 && !strcmp(argv[1],"set"));
    if (!reading && !changing) return 2;
    NSNumber *expected = changing ? argument(argv[2]) : nil;
    NSNumber *target = changing ? argument(argv[3]) : nil;
    if (changing && (!expected || !target || [expected isEqual:target])) return 2;
    BOOL lowTarget = changing && [trialLevels() containsObject:target];
    if (descent && (!lowTarget || ![expected isEqual:@80])) return 2;
    if (lowTarget) return 9;
    if (@available(macOS 26.4, *)) {} else { return 3; }
    id<ManualChargeClient> api = client();
    if (!api) return 3;
    NSError *error = nil;
    NSArray *levels = [api availableChargeLimitsWithError:&error];
    BOOL trialProtocol = NO;
    if (@available(macOS 27.0, *)) trialProtocol = YES;
    if (error || ![levels isKindOfClass:NSArray.class] || !levels.count ||
        levels.count > standardLevels().count + trialLevels().count) return 4;
    for (id item in levels) if (!permitted(item,trialProtocol)) return 4;
    if ([NSSet setWithArray:levels].count != levels.count) return 4;
    // Protocol flags describe the available experimental request path only.
    // Keep the actual advertised list intact, and require an 80% return path.
    BOOL trial = trialProtocol && [levels containsObject:@80];
    // getMCLLimit is the manual setting. currentChargeLimit can separately say
    // 100 while the slider, Shortcuts and the manual limit all say 80.
    uint8_t manual = [api getMCLLimitWithError:&error];
    BOOL lowManual = [trialLevels() containsObject:@(manual)];
    if (error || (![levels containsObject:@(manual)] && !(trial && lowManual))) return 4;
    if (reading) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"levels":levels, @"manual":@(manual), @"trial60":@(trial), @"trialRange":@(trial)}
                                                       options:0 error:&error];
        if (!data || error) return 4;
        return fwrite(data.bytes,1,data.length,stdout)==data.length ? 0 : 4;
    }
    if (![expected isEqual:@(manual)]) return 5;
    if (![levels containsObject:target] || (lowManual && ![target isEqual:@80])) return 5;
    // Bound the race for regular changes and restores as well as trials.
    // PowerUI has no atomic compare-and-set operation.
    NSError *recheckError = nil;
    uint8_t current = [api getMCLLimitWithError:&recheckError];
    if (recheckError || current != manual) return 5;
    // Console ownership can change while a synchronous PowerUI read blocks.
    if (!PizzaUserReady()) return 5;

    // One call only. The Swift transaction verifies it in a fresh process.
    BOOL ok = [api setMCLLimit:target.unsignedCharValue error:&error];
    if (ok && !error) return 0;
    return 6;
}

#ifndef PIZZA_RETURN
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        @try { return run(argc, argv); }
        @catch (NSException *exception) { return 7; }
    }
}
#else
#include "TopUpBridge.h"
#include "OwnerEvents.h"
#include <signal.h>
#include <sys/stat.h>

static PizzaBundleEvents lease={-1,-1};
static pid_t owner=0;
int PizzaReturnArm(void) {
    owner=getppid();
    if (!PizzaUserReady() || owner<=1) return -1;
    int q=PizzaEventsOpen(STDIN_FILENO);
    if (q<0) return -1;
    if (!PizzaEventsWatch(q,owner) || !PizzaBundleWatch(&lease,q,owner) || getppid()!=owner) {
        close(q);PizzaBundleClose(&lease);return -1;
    }
    return q;
}
int PizzaReturnWait(int queue,int seconds) {
    int event=PizzaEventsWait(queue,STDIN_FILENO,owner,seconds);
    if (event!=0) return event;
    char stop=0;
    return (read(STDIN_FILENO,&stop,1)==1 && stop=='x') ? 0 : -2;
}
int PizzaReturnSnapshot(int *mask) {
    @autoreleasepool {
        @try {
            id<ManualChargeClient> api=client();
            NSError *err=nil;
            NSArray *levels=[api availableChargeLimitsWithError:&err];
            if (err || ![levels isKindOfClass:NSArray.class] || !levels.count || levels.count>13) return -1;
            int bits=0;
            for (id item in levels) {
                if (!permitted(item,YES)) return -1;
                int flag=1<<(([item intValue]-40)/5);
                if (bits & flag) return -1;
                bits|=flag;
            }
            int current=[api getMCLLimitWithError:&err];
            if (err || ![levels containsObject:@(current)]) return -1;
            *mask=bits;
            return current;
        } @catch(NSException *e) { return -1; }
    }
}
int PizzaReturnWrite(int level) {
    @autoreleasepool {
        @try {
            if (!PizzaUserReady() || level<80 || level>=100 || level%5) return 2;
            NSString *target=[@(level) stringValue];
            const char *args[]={"PizzaReturn","set","100",target.UTF8String};
            return run(4,args);
        } @catch(NSException *e) { return 7; }
    }
}
#endif
