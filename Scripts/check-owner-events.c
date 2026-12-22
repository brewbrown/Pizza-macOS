// SPDX-License-Identifier: MPL-2.0
// Build with clang -Wall -Werror Scripts/check-owner-events.c -o /tmp/...
// No power API, system daemon, or installed app is used.
#include "../Native/OwnerEvents.h"
#include <assert.h>
#include <stdlib.h>
#include "../Native/BundleEvents.h"
#include <spawn.h>
#include <stdio.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <signal.h>
extern char **environ;
int main(void) {
    int io[2]; assert(socketpair(AF_UNIX,SOCK_STREAM,0,io)==0);
    int queue=PizzaEventsOpen(io[0]); assert(queue>=0);
    assert(!PizzaEventsWatch(queue,0));
    for (int i=0;i<30;i++) {
        pid_t child;
        char *argv[]={"/bin/sleep",i%3==0 ? "0.1":"2",NULL};
        assert(posix_spawn(&child,argv[0],NULL,NULL,argv,environ)==0);
        assert(PizzaEventsWatch(queue,child));
        assert(write(io[1],"x",1)==1);
        assert(PizzaEventsWait(queue,io[0],child,1)==0);
        char c; assert(read(io[0],&c,1)==1);
        if (i%3==2) PizzaEventsDetach(queue,child);
        if (i%3!=0) assert(kill(child,SIGKILL)==0);
        if (i%3!=2) assert(PizzaEventsWait(queue,io[0],child,2)==-2);
        assert(waitpid(child,NULL,0)==child);
        assert(PizzaEventsWait(queue,io[0],child,0)==-1);
    }
    char root[]="/tmp/pizza-vnode.XXXXXXXX";
    assert(mkdtemp(root) && chdir(root)==0);
    for(int i=0;i<5;i++) {
        PizzaBundleEvents b={-1,-1};
        assert(mkdir("Pizza.app",0700)==0);
        int exe=open("Pizza.app/PizzaMenu",O_WRONLY|O_CREAT|O_EXCL,0700);
        assert(exe>=0);
        assert(PizzaBundleWatchPaths(&b,queue,"Pizza.app","Pizza.app/PizzaMenu"));
        if(i==0) assert(rename("Pizza.app","Old.app")==0);
        if(i==1) assert(unlink("Pizza.app/PizzaMenu")==0);
        if(i==2) assert(write(exe,"x",1)==1);
        if(i==3) assert(rename("Pizza.app/PizzaMenu","other")==0);
        if(i==4) {
            PizzaBundleClose(&b);
            assert(write(exe,"x",1)==1);
        }
        assert(close(exe)==0);
        if (i!=4) assert(PizzaEventsWait(queue,io[0],0,2)==-5);
        PizzaBundleClose(&b);
        if(i==0) assert(rename("Old.app","Pizza.app")==0);
        if(i==3) assert(unlink("other")==0);
        if(i!=1 && i!=3) assert(unlink("Pizza.app/PizzaMenu")==0);
        assert(rmdir("Pizza.app")==0);
        assert(PizzaEventsWait(queue,io[0],0,0)==-1);
    }
    assert(chdir("/")==0 && rmdir(root)==0);
    puts("PASS: move, deletion, modification, rename and disarm");
    close(queue);close(io[0]);close(io[1]);
    puts("PASS: 10 normal exits, 10 SIGKILL, 10 disarmed, 30 concurrent socket events");
}
