// SPDX-License-Identifier: MPL-2.0
#include "PizzaSignals.h"
#include <notify.h>
#include <stdint.h>

// This is an observation of an undocumented macOS state, not a command.
// Zero may also be returned before the first publication after boot.
int PizzaReadFullRequest(void) {
    int token = 0;
    if (notify_register_check("com.apple.system.powersources.chargingtofulloverride", &token) != NOTIFY_STATUS_OK)
        return -1;
    uint64_t state = 0;
    uint32_t status = notify_get_state(token, &state);
    notify_cancel(token);
    if (status != NOTIFY_STATUS_OK || state > 1) return -1;
    return (int)state;
}

#include <stdio.h>
static int eventName(char *name,int level,int lowering) {
    if (level==0) return snprintf(name,96,"local.pizza.session.stop");
    if (lowering==4 && level==50) return snprintf(name,96,"local.pizza.session.auto50.pulse");
    if (lowering==3 && level==50) return snprintf(name,96,"local.pizza.session.observe50.pulse");
    if (lowering==2 && level==75) return snprintf(name,96,"local.pizza.session.verify75.pulse");
    if (lowering<0 || lowering>1 || level<50 || level>75 || level%5) return -1;
    return snprintf(name,96,"local.pizza.session.pulse.%d.%d",level,lowering!=0);
}
int PizzaSessionPost(int level,int lowering) {
    char name[96];
    return eventName(name,level,lowering)>0 && notify_post(name)==NOTIFY_STATUS_OK;
}
int PizzaSessionListen(int level,int lowering) {
    char name[96]; int token=0, first=0;
    if (eventName(name,level,lowering)<1 || notify_register_check(name,&token)!=NOTIFY_STATUS_OK) return -1;
    if (notify_check(token,&first)!=NOTIFY_STATUS_OK) { notify_cancel(token); return -1; }
    return token;
}
int PizzaSessionPulse(int token) {
    int changed=0;
    if (token<0 || notify_check(token,&changed)!=NOTIFY_STATUS_OK) return -1;
    return changed ? 1 : 0;
}
void PizzaSessionForget(int token) { if(token>=0) notify_cancel(token); }

#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <string.h>
#include <fcntl.h>
int PizzaRequestCheck(void) {
    struct sockaddr_un a = {0};
    a.sun_family = AF_UNIX;
    a.sun_len = sizeof(a);
    strlcpy(a.sun_path,"/private/var/run/local.pizza.auto50.sock",sizeof(a.sun_path));
    int fd = socket(AF_UNIX,SOCK_STREAM,0);
    if (fd < 0) return 0;
    int ok = fcntl(fd,F_SETFL,O_NONBLOCK) == 0 && connect(fd,(struct sockaddr *)&a,sizeof(a)) == 0;
    close(fd);
    return ok;
}

int PizzaControlRequest(int action, const unsigned char *sessionID) {
    if ((action<60 || action>62) && action!=4 && (action<10 || action>55 || action/10==4 || action%10>5)) return 0;
    struct sockaddr_un addr={0};
    addr.sun_family=AF_UNIX;
    addr.sun_len=sizeof(addr);
    strlcpy(addr.sun_path,"/private/var/run/local.pizza.control.sock",sizeof(addr.sun_path));
    int fd=socket(AF_UNIX,SOCK_STREAM,0);
    if(fd<0) return 0;
    int yes=1,result=0;
    struct timeval timeout={action>=60 ? 12 : action==4 ? 5 : 380,0};
    uid_t uid; gid_t gid;
    uint8_t request[17]={action},reply=0;
    if ((action/10>=2) != (sessionID!=NULL)) { close(fd); return 0; }
    if (sessionID) memcpy(request+1,sessionID,16);
    ssize_t count=sessionID ? 17 : 1;
    if (!setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes)) &&
        !setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout)) &&
        !connect(fd,(struct sockaddr *)&addr,sizeof(addr)) &&
        !getpeereid(fd,&uid,&gid) && uid==0 &&
        write(fd,request,count)==count && read(fd,&reply,1)==1) result=reply;
    close(fd);
    return result;
}
