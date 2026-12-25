// Wait only for our own parent. No keyboard access, login item or polling.
#include <sys/event.h>
#include <sys/wait.h>
#include <libproc.h>
#include <limits.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

static int crashed(int status) {
    if (WIFEXITED(status)) return WEXITSTATUS(status) != 0;
    if (!WIFSIGNALED(status)) return 0;
    switch (WTERMSIG(status)) {
        case SIGABRT: case SIGBUS: case SIGSEGV: case SIGILL: case SIGTRAP: case SIGFPE:
            return 1;
        default: return 0; // quit, force quit, shutdown, update
    }
}

int main(void) {
    pid_t parent = getppid();
    char app[PROC_PIDPATHINFO_MAXSIZE];
    const char suffix[] = ".app/Contents/MacOS/Shift Switcher";
    if (parent <= 1 || proc_pidpath(parent, app, sizeof app) <= 0) return 1;
    size_t length = strlen(app);
    if (length < sizeof suffix || strcmp(app + length - (sizeof suffix - 1), suffix)) return 1;
    app[length - (sizeof suffix - 1) + 4] = 0;
    int queue = kqueue();
    struct kevent watch, event;
    EV_SET(&watch, parent, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT | NOTE_EXITSTATUS, 0, NULL);
    if (queue < 0 || kevent(queue, &watch, 1, NULL, 0, NULL) < 0 || getppid() != parent) return 1;
    int result;
    do { result = kevent(queue, NULL, 0, &event, 1, NULL); } while (result < 0 && errno == EINTR);
    close(queue);
    if (result != 1 || (event.flags & EV_ERROR) || !(event.fflags & NOTE_EXIT)) return 1;
    if (!crashed((int)event.data)) return 0;
    sleep(2);
    execl("/usr/bin/open", "open", "-g", "-a", app, "--args", "--background", "--recovered", NULL);
    return 1;
}
