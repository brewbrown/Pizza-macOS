// SPDX-License-Identifier: MPL-2.0
#pragma once
#include <sys/event.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>

// Only the server obtains a PID, from the authenticated local socket.
static inline int PizzaEventsOpen(int listener) {
    int queue=kqueue();
    if (queue<0) return -1;
    struct kevent change;
    EV_SET(&change,listener,EVFILT_READ,EV_ADD,0,0,NULL);
    if (fcntl(queue,F_SETFD,FD_CLOEXEC) || kevent(queue,&change,1,NULL,0,NULL)) {
        close(queue);
        return -1;
    }
    return queue;
}
static inline int PizzaEventsWatch(int queue,pid_t pid) {
    if (pid<=1) return 0;
    struct kevent change;
    EV_SET(&change,pid,EVFILT_PROC,EV_ADD|EV_ONESHOT,NOTE_EXIT,0,NULL);
    return kevent(queue,&change,1,NULL,0,NULL)==0;
}
static inline void PizzaEventsDetach(int queue,pid_t pid) {
    struct kevent change;
    EV_SET(&change,pid,EVFILT_PROC,EV_DELETE,0,0,NULL);
    (void)kevent(queue,&change,1,NULL,0,NULL);
}
static inline int PizzaEventsWait(int queue,int listener,pid_t watched,int seconds) {
    struct timespec timeout={seconds,0};
    struct kevent event;
    int n=kevent(queue,NULL,0,&event,1,seconds<0 ? NULL : &timeout);
    if (n==0 || (n<0 && errno==EINTR)) return -1;
    if (n<0 || (event.flags & EV_ERROR)) return -3;
    if (event.filter==EVFILT_VNODE) return -5;
    if (event.filter==EVFILT_PROC && watched && event.ident==(uintptr_t)watched &&
        (event.fflags & NOTE_EXIT)) return -2;
    return (event.filter==EVFILT_READ && event.ident==(uintptr_t)listener) ? 0 : -3;
}
