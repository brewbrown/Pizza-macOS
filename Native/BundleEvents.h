// SPDX-License-Identifier: MPL-2.0
#pragma once
#include <libproc.h>
#include <sys/event.h>
#include <sys/stat.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>

// Keep the descriptors open only for the current lease. Neither pathname is
// used to run code, change files, or choose a privileged destination.
typedef struct { int app; int executable; } PizzaBundleEvents;

static inline void PizzaBundleClose(PizzaBundleEvents *b) {
    if (b->app>=0) close(b->app);
    if (b->executable>=0) close(b->executable);
    b->app=b->executable=-1;
}
static inline int PizzaWatchFile(int queue,const char *path,int directory) {
    int fd=open(path,O_EVTONLY|O_NOFOLLOW|O_CLOEXEC|(directory ? O_DIRECTORY : 0));
    if (fd<0) return -1;
    struct kevent change;
    unsigned flags=NOTE_DELETE|NOTE_RENAME|NOTE_REVOKE;
    if (!directory) flags|=NOTE_WRITE|NOTE_EXTEND;
    EV_SET(&change,fd,EVFILT_VNODE,EV_ADD|EV_ONESHOT,flags,0,NULL);
    if (kevent(queue,&change,1,NULL,0,NULL)) { close(fd);return -1; }
    return fd;
}
static inline int PizzaBundleWatchPaths(PizzaBundleEvents *b,int queue,const char *app,const char *exe) {
    PizzaBundleClose(b);
    b->app=PizzaWatchFile(queue,app,1);
    b->executable=PizzaWatchFile(queue,exe,0);
    if (b->app<0 || b->executable<0) { PizzaBundleClose(b);return 0; }
    return 1;
}
static inline int PizzaBundleWatch(PizzaBundleEvents *b,int queue,pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE],bundle[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid,path,sizeof(path))<=0) return 0;
    const char *suffix="/Contents/MacOS/PizzaMenu";
    size_t len=strlen(path), n=strlen(suffix);
    if (len<=n+4 || strcmp(path+len-n,suffix) || strncmp(path+len-n-4,".app",4)) return 0;
    memcpy(bundle,path,len-n);
    bundle[len-n]=0;
    return PizzaBundleWatchPaths(b,queue,bundle,path);
}
