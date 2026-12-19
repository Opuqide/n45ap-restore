#import "restore.h"
#import <signal.h>
#import <unistd.h>

static int usage(void) {
    fputs("usage: restore114 devices\n"
          "       restore114 check   --ipsw FILE [--wtf FILE]\n"
          "       restore114 restore --ipsw FILE [--wtf FILE] [--log FILE] [--yes]\n\n"
          "  devices   list connected devices and their modes\n"
          "  check     verify and resolve an IPSW without touching a device\n"
          "  restore   erase a 1st-generation iPod touch and install iPhone OS 1.1 to 1.1.5\n\n"
          "  --wtf     use this WTF.s5l8900xall.RELEASE.dfu instead of the IPSW's\n"
          "  --yes     skip the ERASE confirmation\n", stderr);
    return 64;
}

static int fail(NSError *error) {
    fprintf(stderr, "\nerror: %s\n", error.localizedDescription.UTF8String);
    return 1;
}

static int run(NSString *command, NSDictionary *options) {
    if ([command isEqual:@"devices"]) return ListDevices();

    NSError *error = nil;
    if (!ApplyFrameworkFix(&error)) return fail(error);

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *ipsw = options[@"--ipsw"];
    if (![fm fileExistsAtPath:ipsw]) return fail(R114Error(1, @"No such file: %@", ipsw));

    NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [@"restore114-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    printf("Verifying and extracting %s\n", ipsw.lastPathComponent.UTF8String);
    Firmware *firmware = [Firmware firmwareWithIPSW:ipsw workDir:work wtf:options[@"--wtf"] error:&error];
    int status = 0;
    if (!firmware) {
        status = fail(error);
    } else {
        printf("%s", firmware.summary.UTF8String);
        if (!firmware.isSupported) {
            status = fail(R114Error(1, @"This is not one of Apple's supported IPSWs, or it is damaged "
                                       @"(its SHA-1 matches none of them):\n%@", Firmware.supportedReleases));
        } else if ([command isEqual:@"check"]) {
            printf("OK: genuine %s firmware, and every file the restore needs is present.\n", firmware.version.UTF8String);
        } else {
            NSString *log = options[@"--log"] ?:
                [NSString stringWithFormat:@"restore114-%ld.log", (long)NSDate.date.timeIntervalSince1970];
            if (!log.isAbsolutePath) log = [fm.currentDirectoryPath stringByAppendingPathComponent:log];
            printf("Log        %s\n\n", log.UTF8String);
            if (!PauseDeviceAgents(&error))
                status = fail(error);
            else if (RunRestore(firmware, options[@"--yes"] != nil, log, &error))
                printf("Done. The iPod is rebooting into iPhone OS %s.\n", firmware.version.UTF8String);
            else
                status = fail(error);
            ResumeDeviceAgents();
        }
    }
    [fm removeItemAtPath:work error:nil];
    return status;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
        if (args.count < 2) return usage();
        NSString *command = args[1];
        NSMutableDictionary *options = [NSMutableDictionary dictionary];
        for (NSUInteger i = 2; i < args.count; i++) {
            if ([args[i] isEqual:@"--yes"]) options[args[i]] = @YES;
            else if ([@[@"--ipsw", @"--wtf", @"--log"] containsObject:args[i]] && i + 1 < args.count) {
                options[args[i]] = args[i + 1];
                i++;
            } else return usage();
        }
        if (![@[@"devices", @"check", @"restore"] containsObject:command]) return usage();
        if (![command isEqual:@"devices"] && !options[@"--ipsw"]) return usage();

        // An interrupted restore leaves the iPod needing another one, so make
        // Ctrl-C deliberate.
        signal(SIGINT, SIG_IGN);
        dispatch_source_t interrupt =
            dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
        __block BOOL warned = ![command isEqual:@"restore"];
        dispatch_source_set_event_handler(interrupt, ^{
            if (warned) _exit(130);
            warned = YES;
            fputs("\nStopping mid-restore leaves the iPod unusable until it is restored again. "
                  "Press Ctrl-C again to stop.\n", stderr);
        });
        dispatch_resume(interrupt);

        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            int status = run(command, options);
            fflush(NULL);
            exit(status);
        });
        CFRunLoopRun();
    }
    return 0;
}
