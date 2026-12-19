// Test driver for agents.m, built with stand-in agent names. Pauses them, says so, then
// resumes on a line of input ("crash" aborts instead).
#import "restore.h"
#import <signal.h>
NSError *R114Error(NSInteger code, NSString *format, ...) { return [NSError errorWithDomain:@"test" code:code userInfo:nil]; }
int main(void) {
    signal(SIGINT, SIG_DFL); // bash starts background jobs with it ignored
    @autoreleasepool {
        if (!PauseDeviceAgents(NULL)) return 1;
        puts("paused");
        fflush(stdout);
        char line[16] = "";
        fgets(line, sizeof line, stdin);
        if (strncmp(line, "crash", 5) == 0) abort();
        ResumeDeviceAgents();
        puts("resumed");
    }
    return 0;
}
