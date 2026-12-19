#import "restore.h"
#import <libproc.h>
#import <signal.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

// macOS's device agents upload their own, newer WTF as soon as an iPod enters DFU, and
// that WTF refuses 1.x's iBSS. They are suspended rather than killed, because launchd
// restarts a killed agent.
//
// Resuming is left to a small helper that waits for this process to close a pipe. That
// happens however the process ends, even if it crashes or is force-killed.

#ifndef AGENT_NAMES // the tests substitute stand-ins
#define AGENT_NAMES "AMPDevicesAgent", "AMPDeviceDiscoveryAgent", "MobileDeviceUpdater"
#endif
static const char *const kAgents[] = {AGENT_NAMES};
#define kAgentCount (sizeof kAgents / sizeof *kAgents)

static pid_t helper;
static int helperPipe = -1;
static dispatch_source_t timer;
static dispatch_queue_t queue;

static void suspendAgents(void) {
    static pid_t pids[16384];
    int count = proc_listallpids(pids, sizeof pids);
    for (int i = 0; i < count; i++) {
        char name[64] = "";
        if (proc_name(pids[i], name, sizeof name) <= 0) continue;
        for (size_t a = 0; a < kAgentCount; a++)
            if (strcmp(name, kAgents[a]) == 0) kill(pids[i], SIGSTOP);
    }
}

static BOOL startHelper(void) {
    int fds[2];
    if (pipe(fds) != 0) return NO;
    // Only this process may hold the write end, or the helper would never see it close.
    fcntl(fds[1], F_SETFD, FD_CLOEXEC);

    char *argv[5 + kAgentCount] = {"sh", "-c", "read _; exec /usr/bin/killall -CONT \"$@\"", "sh"};
    for (size_t a = 0; a < kAgentCount; a++) argv[4 + a] = (char *)kAgents[a];

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, fds[0], STDIN_FILENO);
    posix_spawn_file_actions_addclose(&actions, fds[0]);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    // Its own session, so Ctrl-C or closing the terminal does not reach it.
    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSID);
    char *environment[] = {NULL};
    int rc = posix_spawn(&helper, "/bin/sh", &actions, &attributes, argv, environment);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    close(fds[0]);
    if (rc != 0) {
        close(fds[1]);
        return NO;
    }
    helperPipe = fds[1];
    return YES;
}

BOOL PauseDeviceAgents(NSError **error) {
    if (!startHelper()) {
        if (error) *error = R114Error(1, @"Could not prepare to pause the macOS device agents. Nothing was sent.");
        return NO;
    }
    suspendAgents();
    // macOS can start one of them on demand in the middle of a restore.
    queue = dispatch_queue_create("agents", DISPATCH_QUEUE_SERIAL);
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 4, NSEC_PER_SEC / 20);
    dispatch_source_set_event_handler(timer, ^{ suspendAgents(); });
    dispatch_resume(timer);
    return YES;
}

void ResumeDeviceAgents(void) {
    if (helperPipe < 0) return;
    dispatch_source_cancel(timer);
    dispatch_sync(queue, ^{}); // no suspendAgents() can run after this
    close(helperPipe);
    helperPipe = -1;
    while (waitpid(helper, NULL, 0) < 0 && errno == EINTR) {}
}
