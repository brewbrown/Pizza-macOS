// SPDX-License-Identifier: MPL-2.0
#import <Foundation/Foundation.h>
#include "SessionIO.h"
#include <notify.h>
#include <pwd.h>
#include <signal.h>
#include "OwnerEvents.h"
#include "BundleEvents.h"
#include <libproc.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <string.h>
#include <unistd.h>

// Linked only into the standalone session helper. No user-supplied domains,
// keys, paths or commands. Never enable a disabled policy or change its owner.
static CFStringRef const domain = CFSTR("com.apple.smartcharging.topoffprotection");
static volatile sig_atomic_t stopping = 0;
static int installed = 0;

static void stopSession(int sig) {
    (void)sig;
    stopping = 1;
}

int PizzaSessionInstallSignals(void) {
    if (installed) return 1;
    struct sigaction sa = {0};
    sa.sa_handler = stopSession;
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGINT,&sa,NULL) || sigaction(SIGHUP,&sa,NULL) ||
        sigaction(SIGTERM,&sa,NULL) || signal(SIGPIPE,SIG_IGN)==SIG_ERR) return 0;
    installed = 1;
    return 1;
}

int PizzaSessionStopped(void) {
    return stopping != 0;
}

int PizzaSessionReady(void) {
#if defined(__arm64__)
    if (getuid() != 0 || geteuid() != 0) return 0;
    struct passwd *root = getpwuid(0);
    if (!root || !root->pw_dir || strcmp(root->pw_dir,"/var/root") != 0) return 0;
    @autoreleasepool {
        NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
        return v.majorVersion >= 27 &&
               [NSHomeDirectory() isEqualToString:@"/var/root"];
    }
#else
    return 0;
#endif
}

static int exactInteger(id value) {
    if (!value || CFGetTypeID((__bridge CFTypeRef)value) != CFNumberGetTypeID()) return -1;
    CFNumberRef n = (__bridge CFNumberRef)value;
    int result = -1;
    if (CFNumberIsFloatType(n) || !CFNumberGetValue(n,kCFNumberIntType,&result)) return -1;
    return result;
}

int PizzaSessionGet(void) {
    @autoreleasepool {
        @try {
            if (!PizzaSessionReady() ||
                !CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)) return -1;
            NSArray *keys = @[@"MCLFeatureState",@"mclLimitValue"];
            NSDictionary *snapshot = CFBridgingRelease(CFPreferencesCopyMultiple(
                (__bridge CFArrayRef)keys,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost));
            if (exactInteger(snapshot[@"MCLFeatureState"]) != 1) return -1;
            int limit = exactInteger(snapshot[@"mclLimitValue"]);
            return limit >= 50 && limit <= 100 && limit % 5 == 0 ? limit : -1;
        } @catch (NSException *exception) { return -1; }
    }
}

static int experimental(int value) {
    return value >= 50 && value <= 75 && value % 5 == 0;
}

void PizzaSessionRemind(int target) {
    if (!installed || stopping || !experimental(target) || PizzaSessionGet() != target || stopping) return;
    // Best effort only. The caller still requires a matching powerd registration.
    (void)notify_post("com.apple.smartcharging.defaultschanged");
}

int PizzaSessionChange(int expected, int target) {
    const int lowering = expected == 80 && experimental(target);
    if (!lowering && !(experimental(expected) && target == 80)) return 0;
    if (!installed || (lowering && stopping)) return 0;
    @autoreleasepool {
        @try {
            NSNumber *next = @(target);
            // No atomic compare-and-set exists. Minimize the gap, and permit
            // restoration even when a signal has requested termination.
            if (PizzaSessionGet() != expected || (lowering && stopping)) return 0;
            CFPreferencesSetValue(CFSTR("mclLimitValue"),(__bridge CFPropertyListRef)next,
                                  domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
            // Get synchronizes the exact same preference scope before reading.
            if (PizzaSessionGet() != target) return -1;
            if (notify_post("com.apple.smartcharging.defaultschanged") != NOTIFY_STATUS_OK) return -1;
            return 1;
        } @catch (NSException *exception) { return -1; }
    }
}

#include <launch.h>
#include <sys/socket.h>
#include <fcntl.h>
int PizzaAcceptCheck(void) {
    int *fds = NULL, received = 0;
    size_t count = 0;
    if (launch_activate_socket("Check",&fds,&count) != 0) return 0;
    for (size_t i=0;i<count;i++) {
        if (fcntl(fds[i],F_SETFL,O_NONBLOCK)==0) {
            for (int j=0;j<16;j++) {
                int peer = accept(fds[i],NULL,NULL);
                if (peer<0) break;
                close(peer);
                received=1;
            }
        }
        close(fds[i]);
    }
    free(fds);
    return received;
}

#import <Security/Security.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <poll.h>

// Bind each request to the console user's running copy of this exact app.
static NSString *clientPin, *candidatePin;
void PizzaControlPins(const char *current, const char *candidate) {
    clientPin = current ? [NSString stringWithUTF8String:current] : nil;
    candidatePin = candidate ? [NSString stringWithUTF8String:candidate] : nil;
}
static BOOL signedPeer(int fd, audit_token_t *identity, NSString *pin) {
    audit_token_t tok;
    socklen_t size = sizeof(tok);
    uid_t uid; gid_t gid;
    struct stat console;
    if (getpeereid(fd,&uid,&gid) || !uid || stat("/dev/console",&console) || console.st_uid!=uid ||
        getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,&tok,&size) || size!=sizeof(tok)) return NO;
    if (pin.length!=40 || [pin rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].location!=NSNotFound) return NO;
    SecCodeRef peer=NULL;
    NSDictionary *attrs = @{(__bridge NSString *)kSecGuestAttributeAudit:[NSData dataWithBytes:&tok length:size]};
    SecRequirementRef requirement=NULL;
    NSString *rule=[NSString stringWithFormat:@"cdhash H\"%@\"",pin];
    BOOL ok=!SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)attrs,0,&peer) &&
            !SecRequirementCreateWithString((__bridge CFStringRef)rule,0,&requirement) &&
            !SecCodeCheckValidity(peer,0,requirement);
    if (requirement) CFRelease(requirement);
    if (peer) CFRelease(peer);
    if (ok && identity) *identity=tok;
    return ok;
}
static BOOL pizzaPeer(int fd, audit_token_t *identity) {
    return signedPeer(fd,identity,clientPin);
}
int PizzaControlCandidate(int fd) {
    return candidatePin && signedPeer(fd,NULL,candidatePin);
}
static int eventQueue = -1, listener = -1;
static pid_t watched = 0;
static PizzaBundleEvents bundleEvents={-1,-1};
static audit_token_t appIdentity;

unsigned int PizzaConsoleUser(void) {
    struct stat console;
    return stat("/dev/console",&console) ? 0 : console.st_uid;
}
int PizzaControlOwner(int fd) {
    audit_token_t current;
    return watched && pizzaPeer(fd,&current) && !memcmp(&current,&appIdentity,sizeof(current));
}
void PizzaControlDisarm(void) {
    PizzaBundleClose(&bundleEvents);
    if (!watched) return;
    PizzaEventsDetach(eventQueue,watched);
    watched=0;
}
int PizzaControlArm(int fd) {
    pid_t pid=0;
    socklen_t len=sizeof(pid);
    if (watched || !pizzaPeer(fd,&appIdentity) ||
        getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&len) || len!=sizeof(pid) || pid<=1) return 0;
    if (!PizzaEventsWatch(eventQueue,pid)) return 0;
    watched=pid;
    if (PizzaBundleWatch(&bundleEvents,eventQueue,pid) && PizzaControlOwner(fd) && PizzaControlAlive(fd)) return 1;
    PizzaControlDisarm();
    return 0;
}
// Prepare the successor on a second queue. Failure never detaches the
// original PID, executable or app bundle. No PID or path comes from the UI.
static int nextQueue = -1;
static pid_t nextPID;
static audit_token_t nextIdentity;
static PizzaBundleEvents nextBundle={-1,-1};
void PizzaTransferFinish(int commit) {
    if (nextQueue<0) return;
    if (commit) {
        PizzaControlDisarm();
        close(eventQueue);
        eventQueue=nextQueue; watched=nextPID;
        bundleEvents=nextBundle; appIdentity=nextIdentity;
        clientPin=candidatePin; candidatePin=nil;
    } else {
        PizzaBundleClose(&nextBundle);
        close(nextQueue);
    }
    nextQueue=-1; nextPID=0;
    nextBundle=(PizzaBundleEvents){-1,-1};
}
int PizzaTransferPrepare(int fd) {
    socklen_t len=sizeof(nextPID);
    if (!watched || nextQueue>=0 || !candidatePin || stopping ||
        !signedPeer(fd,&nextIdentity,candidatePin) ||
        getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&nextPID,&len) || len!=sizeof(nextPID) ||
        nextPID<=1 || nextPID==watched || (nextQueue=PizzaEventsOpen(listener))<0) return 0;
    if (PizzaEventsWatch(nextQueue,nextPID) && PizzaBundleWatch(&nextBundle,nextQueue,nextPID)
        && PizzaControlCandidate(fd) && PizzaControlAlive(fd) && !stopping) return 1;
    PizzaTransferFinish(0);
    return 0;
}
int PizzaControlStart(void) {
    size_t count=0; int *fds=NULL;
    if (launch_activate_socket("Control",&fds,&count) || count!=1) return 0;
    listener=fds[0]; free(fds);
    if (fcntl(listener,F_SETFL,O_NONBLOCK) || fcntl(listener,F_SETFD,FD_CLOEXEC)) return 0;
    eventQueue=PizzaEventsOpen(listener);
    return eventQueue>=0;
}
// -1: no event, -2: owner exited, -3: failure, -4: invalid client.
int PizzaControlNext(int timeoutSeconds) {
    int result=PizzaEventsWait(eventQueue,listener,watched,timeoutSeconds);
    if (result==-5 || result==-2) { PizzaControlDisarm(); return -2; }
    if (result) return result;
    int client=accept(listener,NULL,NULL);
    if (client<0) return errno==EAGAIN || errno==EINTR ? -4 : -3;
    struct timeval timeoutRead={3,0};
    int yes=1;
    if (fcntl(client,F_SETFL,0) || fcntl(client,F_SETFD,FD_CLOEXEC) ||
        setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeoutRead,sizeof(timeoutRead)) ||
        setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes)) || (!pizzaPeer(client,NULL) && !PizzaControlCandidate(client))) {
        close(client); return -4;
    }
    return client;
}

int PizzaOtherController(void) {
    if (access("/Library/LaunchDaemons/local.pizza.auto50.plist",F_OK)==0 ||
        access("/Library/LaunchDaemons/batt.plist",F_OK)==0 ||
        access("/Library/LaunchDaemons/com.charlie0129.batt.plist",F_OK)==0 ||
        access("/Library/LaunchDaemons/com.wixe.chargeplan.daemon.plist",F_OK)==0 ||
        access("/Library/LaunchDaemons/com.tyldra.chargectl.daemon.plist",F_OK)==0) return 1;
    int size=proc_listpids(PROC_ALL_PIDS,0,NULL,0);
    if (size<=0) return 1;
    size+=1024;
    pid_t *pids=malloc(size);
    if (!pids) return 1;
    int bytes=proc_listpids(PROC_ALL_PIDS,0,pids,size);
    BOOL conflict=bytes<=0 || bytes>=size;
    for (int i=0; !conflict && i<bytes/(int)sizeof(pid_t); i++) {
        char name[256]={0};
        if (pids[i]<=1 || proc_name(pids[i],name,sizeof(name))<=0) continue;
        for (NSString *other in @[@"AlDente",@"Ampere",@"batt",@"Chargectl",@"Chargectl Service",
                @"ChargePlan",@"BatFi",@"Energiza",@"Battery Toolkit",@"battery",@"Chargeberry",
                @"Stasis",@"Thorion",@"BattOpt",@"CellKeep",@"OpenDente",@"Charge Control",
                @"BatteryKit",@"MacBookBatteryMonitor",@"Juicy",@"Liwu",@"ChargeWatch",@"Battery Limit"]) {
            if (strcasecmp(name,other.UTF8String)==0) { conflict=YES; break; }
        }
    }
    free(pids);
    return conflict;
}
int PizzaPowerInterface(void) {
    static void *lib;
    if (!lib) lib=dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI",RTLD_LAZY|RTLD_LOCAL);
    Class cls=lib ? NSClassFromString(@"PowerUISmartChargeClient") : Nil;
    if (!cls) return 0;
    NSArray *names=@[@"initWithClientName:",@"availableChargeLimitsWithError:",@"getMCLLimitWithError:",@"setMCLLimit:error:"];
    const char *types[]={"@24@0:8@16","@24@0:8^@16","C24@0:8^@16","B28@0:8C16^@20"};
    for (unsigned i=0;i<4;i++) {
        Method m=class_getInstanceMethod(cls,NSSelectorFromString(names[i]));
        if (!m || strcmp(method_getTypeEncoding(m),types[i])) return 0;
    }
    return 1;
}
int PizzaControlAlive(int fd) {
    struct pollfd p={fd,POLLIN,0};
    return poll(&p,1,0)==0;
}
