// SPDX-License-Identifier: MPL-2.0
#import <Foundation/Foundation.h>
#include "Desk60IO.h"
#include <notify.h>
#include <signal.h>
#include <unistd.h>
#include <pwd.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <fcntl.h>

#if PIZZA_DEVELOPMENT_BACKEND

// Fixed operation with no install, no elevation, no file path or domain input.
// Do not touch another account's settings, disabled policies or new OS formats.
static CFStringRef const domain = CFSTR("com.apple.smartcharging.topoffprotection");
static volatile sig_atomic_t stopping = 0;
static BOOL armed = NO;
static int ownerFD = -1;
static NSString *activeID;
static CFStringRef const labDomain = CFSTR("local.pizza.desk60.experiment");
static CFStringRef const receipt = CFSTR("request");
static NSDictionary *readRecord(void) {
    if (!CFPreferencesSynchronize(labDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost))
        return @{@"state":@"invalid"};
    id value = CFBridgingRelease(CFPreferencesCopyValue(receipt,labDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost));
    return !value || [value isKindOfClass:NSDictionary.class] ? value : @{@"state":@"invalid"};
}
static BOOL writeRecord(NSString *phase) {
    if (!armed || ownerFD < 0 || !activeID) return NO;
    NSDictionary *record = phase ? @{@"requestID":activeID,@"original":@80,@"target":@60,@"phase":phase} : nil;
    CFPreferencesSetValue(receipt,(__bridge CFPropertyListRef)record,labDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (!CFPreferencesSynchronize(labDomain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)) return NO;
    NSDictionary *check = readRecord();
    return record ? [record isEqual:check] : check==nil;
}
static BOOL owned(NSDictionary *r) {
    return [r[@"requestID"] isEqual:activeID] && [r[@"original"] isEqual:@80] &&
        [r[@"target"] isEqual:@60] && [r[@"phase"] isEqual:@"confirmed"];
}
static void stopTrial(int sig) { (void)sig; stopping = 1; }
static BOOL applicable(void) {
    struct passwd *root = getpwuid(0);
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    return getuid()==0 && geteuid()==0 && root && root->pw_dir &&
           strcmp(root->pw_dir,"/var/root")==0 && [NSHomeDirectory() isEqualToString:@"/var/root"] &&
           v.majorVersion==27 && v.minorVersion==2;
}
int labArmed(void) {
    if (!applicable() || !isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO)) return 0;
    struct sigaction sa = {0};
    sa.sa_handler = stopTrial;
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGINT,&sa,NULL) || sigaction(SIGTERM,&sa,NULL) || sigaction(SIGHUP,&sa,NULL)) return 0;
    int fd = open("/var/root/Library/Preferences/local.pizza.desk60.lock",
                  O_RDWR|O_EXLOCK|O_NONBLOCK|O_CREAT|O_CLOEXEC|O_NOFOLLOW,0600);
    if (fd < 0) return 0;
    struct stat info;
    if (fstat(fd,&info) || !S_ISREG(info.st_mode) || info.st_uid!=0 ||
        (info.st_mode & 077) || info.st_nlink!=1) { close(fd); return 0; }
    ownerFD = fd;
    armed = YES;
    return 1;
}
int labStopping(void) { return (int)stopping; }
static int number(CFStringRef key) {
    CFPropertyListRef value = CFPreferencesCopyValue(key,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    if (!value) return -1;
    int n = -1;
    if (CFGetTypeID(value)!=CFNumberGetTypeID() ||
        CFNumberIsFloatType((CFNumberRef)value) ||
        !CFNumberGetValue((CFNumberRef)value,kCFNumberIntType,&n)) n = -1;
    CFRelease(value);
    return n;
}
int labSavedLimit(void) {
    if (!armed || ownerFD < 0 || !applicable() || !CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)) return -1;
    if (number(CFSTR("MCLFeatureState"))!=1) return -1;
    return number(CFSTR("mclLimitValue"));
}
int labRecoverable(void) {
    if (!armed || ownerFD < 0 || activeID || labSavedLimit()!=60) return 0;
    NSDictionary *r=readRecord();
    NSString *identifier=r[@"requestID"];
    if (![identifier isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:identifier]) return 0;
    activeID=[identifier copy];
    return owned(r);
}
void labObserveExternalChange(void) {
    if (armed && activeID && owned(readRecord())) (void)writeRecord(@"external");
}
int labCommitLimit(int old, int next) {
    if (!((old==80 && next==60) || (old==60 && next==80)) || labSavedLimit()!=old) return 0;
    if (!armed || ownerFD<0) return 0;
    if (next==60) {
        if (stopping || activeID || readRecord()) return 0;
        activeID = [NSUUID UUID].UUIDString;
        if (!writeRecord(@"pending")) return 0;
        if (stopping || labSavedLimit()!=80) { (void)writeRecord(nil); return 0; }
    } else if (!activeID || !owned(readRecord()) || labSavedLimit()!=60) { return 0; }
    CFNumberRef value = CFNumberCreate(NULL,kCFNumberIntType,&next);
    if (!value) return 0;
    CFPreferencesSetValue(CFSTR("mclLimitValue"),value,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
    CFRelease(value);
    if (!CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        || labSavedLimit()!=next) return -1;
    if (next==60 && !writeRecord(@"confirmed")) return -1;
    if (notify_post("com.apple.smartcharging.defaultschanged")!=NOTIFY_STATUS_OK) return -1;
    if (next==80 && !writeRecord(nil)) return -1;
    return 1;
}
#endif
