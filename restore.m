#import "restore.h"
#import <MobileDevice/MobileDevice.h>
#import <MobileDevice/MobileRestore.h>
#import <MobileDevice/MobileRestore_Private.h>
#import <MobileDevice/AMRestore.h>
#import <MobileDevice/AMRestorePrivate.h>
#import <unistd.h>

// The low-level AMRestorePerform* calls are used one stage at a time instead of
// AMRestorableDeviceRestore(), which starts from whatever mode the device is in.
// From a newer iBoot that ends in error 20 ("Cannot restore older epoch without
// using DFU"), so the order has to be:
//
//   DFU 0x1222 --WTF--> DFU (WTF running) --iBSS--> Recovery --ramdisk--> Restore OS

#define kBootromDFUProductID 0x1222
#define kOldRecoveryProductID 0x1280 // iPhone OS 1.x iBoot/iBSS; 2.0 and later use 0x1281

static const char *stateName(AMRestorableDeviceState state) {
    switch (state) {
        case kAMRestorableDeviceStateDFU:       return "DFU";
        case kAMRestorableDeviceStateRecovery:  return "Recovery";
        case kAMRestorableDeviceStateRestoreOS: return "Restore OS";
        case kAMRestorableDeviceStateBootedOS:  return "Normal";
        default:                                return "Unknown";
    }
}

#pragma mark - Device tracking

/// Collects framework events so the restore thread can block on the next one.
@interface DeviceMonitor : NSObject
- (BOOL)start:(NSError **)error;
/// Next connection newer than the last one returned, or nil on timeout.
/// `location` 0 matches any port.
- (id)nextDeviceAtLocation:(uint32_t)location timeout:(NSTimeInterval)timeout;
- (NSArray *)connectedDevices;
- (void)watchUSBConfiguration;
@end

@implementation DeviceMonitor {
    NSCondition *_cond;
    NSMutableArray *_pending, *_connected;
}

static void deviceEvent(AMRestorableDeviceRef device, AMRestorableDeviceEvent event, void *context) {
    [(__bridge DeviceMonitor *)context handle:device event:event];
}

- (void)handle:(AMRestorableDeviceRef)ref event:(AMRestorableDeviceEvent)event {
    id device = (__bridge id)ref;
    [_cond lock];
    [_pending removeObjectIdenticalTo:device];
    [_connected removeObjectIdenticalTo:device];
    if (event == kAMRestorableDeviceEventDiscovered) {
        [_pending addObject:device];
        [_connected addObject:device];
    }
    [_cond broadcast];
    [_cond unlock];
}

- (BOOL)start:(NSError **)error {
    _cond = [NSCondition new];
    _pending = [NSMutableArray array];
    _connected = [NSMutableArray array];
    CFErrorRef cfError = NULL;
    AMRestorableClientID client =
        AMRestorableDeviceRegisterForNotifications(deviceEvent, (__bridge void *)self, &cfError);
    NSError *underlying = CFBridgingRelease(cfError);
    if (client != kAMRestorableInvalidClientID) return YES;
    if (error) *error = underlying ?: R114Error(1, @"Could not register for device notifications");
    return NO;
}

- (id)nextDeviceAtLocation:(uint32_t)location timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    id found = nil;
    [_cond lock];
    for (;;) {
        for (id device in _pending) {
            uint32_t where = AMRestorableDeviceGetLocationID((__bridge AMRestorableDeviceRef)device);
            if (!location || !where || where == location) { found = device; break; }
        }
        if (found) [_pending removeObjectIdenticalTo:found];
        if (found || ![_cond waitUntilDate:deadline]) break;
    }
    [_cond unlock];
    return found;
}

/// Keeps the iPod on the configuration usbmuxd needs, for as long as `self` is in use.
- (void)watchUSBConfiguration {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        IOReturn lastError = kIOReturnSuccess;
        for (;; [NSThread sleepForTimeInterval:1]) {
            IOReturn status;
            MuxResult result = SelectMuxConfiguration(&status);
            if (result == kMuxSwitched) printf("\n    Switched the iPod to its usbmux USB configuration");
            if (result == kMuxFailed && status != lastError) {
                printf("\n    Could not switch the iPod's USB configuration (0x%08x); retrying", status);
                lastError = status;
            }
            fflush(stdout);
        }
    });
}

- (NSArray *)connectedDevices {
    [_cond lock];
    NSArray *copy = [_connected copy];
    [_cond unlock];
    return copy;
}
@end

int ListDevices(void) {
    DeviceMonitor *monitor = [DeviceMonitor new];
    NSError *error = nil;
    if (![monitor start:&error]) {
        fprintf(stderr, "error: %s\n", error.localizedDescription.UTF8String);
        return 1;
    }
    [NSThread sleepForTimeInterval:3];
    NSArray *devices = monitor.connectedDevices;
    if (!devices.count) puts("No devices found.");
    for (id object in devices) {
        AMRestorableDeviceRef device = (__bridge AMRestorableDeviceRef)object;
        AMRestorableDeviceState state = AMRestorableDeviceGetState(device);
        printf("%-10s location 0x%08x", stateName(state), AMRestorableDeviceGetLocationID(device));
        if (state == kAMRestorableDeviceStateDFU || state == kAMRestorableDeviceStateRecovery)
            printf("  USB 0x%04x  type 0x%08x", AMRestorableDeviceGetProductID(device),
                   AMRestorableDeviceGetProductType(device));
        uint32_t chip = AMRestorableDeviceGetChipID(device), board = AMRestorableDeviceGetBoardID(device);
        printf("  chip 0x%x  board 0x%x%s", chip, board,
               chip == kChipID && board == kBoardID ? "  <- iPod touch (1st generation)" : "");
        if (state == kAMRestorableDeviceStateDFU && chip == kChipID)
            printf("%s", AMRestorableDeviceGetProductID(device) == kBootromDFUProductID
                   ? "  [ready to restore]" : "  [newer WTF running: re-enter DFU]");
        putchar('\n');
    }
    return 0;
}

#pragma mark - Progress

static void showProgress(int operation, int progress) {
    static int lastOperation = -1, lastProgress = -2;
    @synchronized (NSFileHandle.class) {
        if (operation == lastOperation && progress == lastProgress) return;
        BOOL tty = isatty(STDOUT_FILENO);
        if (operation != lastOperation) {
            NSString *name = CFBridgingRelease(AMRLocalizedCopyStringForAMROperation(operation));
            printf("\n    %s", name.UTF8String);
        }
        if (progress >= 0 && tty)
            printf("\r\033[34C%3d%%", progress);
        lastOperation = operation;
        lastProgress = progress;
        fflush(stdout);
    }
}

static void dfuProgress(AMDFUModeDeviceRef d, int op, int progress, void *ctx) { showProgress(op, progress); }
static void recoveryProgress(AMRecoveryModeDeviceRef d, int op, int progress, void *ctx) { showProgress(op, progress); }

#define kRestoringImageOperation 13
static BOOL systemImageSent;
static void restoreProgress(AMRestoreModeDeviceRef d, int op, int progress, void *ctx) {
    if (op == kRestoringImageOperation && progress == 100) systemImageSent = YES;
    showProgress(op, progress);
}

static NSString *describe(int code) {
    NSString *text = CFBridgingRelease(AMRLocalizedCopyStringForAMRError(code));
    return [NSString stringWithFormat:@"%@ (error %d)", text ?: @"Unknown error", code];
}

#pragma mark - Stages

static NSString *const kDFUInstructions =
    @"To enter DFU mode: hold Top and Home for 10 seconds, release Top, and keep holding Home\n"
    @"for about 15 more. The screen stays black. An Apple or iTunes logo means try again.\n";

static NSString *const kNewerWTFHelp =
    @"The iPod is running a newer WTF (USB 0x1227), which refuses 1.x's iBSS. Nothing was sent.\n"
    @"macOS uploaded it before its agents were paused. Leave this running and re-enter DFU mode.\n\n";

@interface RestoreSession : NSObject
@property Firmware *firmware;
@property NSString *logPath;
@property BOOL skipConfirmation;
@property DeviceMonitor *monitor;
@property uint32_t location;
@property int wtfSent, ibssSent;
@property BOOL verified, resuming;
@property uint32_t restoreOSID; // usbmuxd device ID
@end

@implementation RestoreSession

- (BOOL)confirm {
    if (self.restoreOSID || self.resuming)
        printf("It was left partway through a restore. If that was for a version other than %s,\n"
               "stop here and start again from DFU mode.\n", self.firmware.version.UTF8String);
    if (self.skipConfirmation) return YES;
    printf("\nThis installs iPhone OS %s and ERASES EVERYTHING on the connected device.\n"
           "Type ERASE to continue: ", self.firmware.version.UTF8String);
    fflush(stdout);
    char line[64] = "";
    return fgets(line, sizeof line, stdin) && strcmp(line, "ERASE\n") == 0;
}

/// Finds the device to restore. It has to be in DFU with USB ID 0x1222: the bootrom,
/// or a 1.x WTF. A newer WTF accepts the iBSS upload, then drops it.
/// 1.x recovery mode is accepted too, so a run that stopped there can be resumed.
- (id)waitForStart:(NSError **)error {
    [NSThread sleepForTimeInterval:2]; // let already-connected devices arrive
    int dfuCount = 0;
    for (id d in self.monitor.connectedDevices)
        dfuCount += AMRestorableDeviceGetState((__bridge AMRestorableDeviceRef)d) == kAMRestorableDeviceStateDFU;
    if (dfuCount > 1) {
        *error = R114Error(1, @"More than one device is in DFU mode. Leave only the iPod connected.");
        return nil;
    }
    BOOL prompted = NO;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:600];
    while (deadline.timeIntervalSinceNow > 0) {
        id device = [self.monitor nextDeviceAtLocation:0 timeout:1];
        uint32_t where = 0;
        if (!device && (self.restoreOSID = FindRestoreOS(0, &where))) {
            self.location = where;
            return nil;
        }
        if (device) {
            AMRestorableDeviceState state = AMRestorableDeviceGetState((__bridge AMRestorableDeviceRef)device);
            AMRestorableDeviceRef ref = (__bridge AMRestorableDeviceRef)device;
            if (state == kAMRestorableDeviceStateRecovery &&
                AMRestorableDeviceGetProductID(ref) == kOldRecoveryProductID) {
                self.resuming = YES;
                return device;
            }
            if (state != kAMRestorableDeviceStateDFU)
                printf("Found a device in %s mode; this restore has to start from DFU mode.\n", stateName(state));
            else if (AMRestorableDeviceGetProductID((__bridge AMRestorableDeviceRef)device) == kBootromDFUProductID)
                return device;
            else
                printf("%s", kNewerWTFHelp.UTF8String);
        }
        if (!prompted) printf("Waiting for an iPod in DFU mode.\n%s", kDFUInstructions.UTF8String);
        prompted = YES;
        fflush(stdout);
    }
    *error = R114Error(1, @"No device entered DFU mode within 10 minutes.");
    return nil;
}

- (BOOL)runDFU:(AMDFUModeDeviceRef)device error:(NSError **)error {
    uint32_t type = AMDFUModeDeviceGetProductType(device);
    BOOL bootrom = AMDFUModeDeviceGetProductID(device) == kBootromDFUProductID && (type & 0xffff) == 0;

    if (!bootrom) {
        // The bootrom does not report a board, but WTF does: 1.x's through the USB
        // release number (PID 0x1222), later ones through the serial string (0x1227).
        uint32_t chip = AMDFUModeDeviceGetChipID(device), board = AMDFUModeDeviceGetBoardID(device);
        if (chip != kChipID || board != kBoardID) {
            *error = R114Error(1, @"This is not a 1st-generation iPod touch (chip 0x%x, board 0x%x). "
                                  @"Nothing was written to it.", chip, board);
            return NO;
        }
    }

    NSString *file = bootrom ? self.firmware.wtf : self.firmware.ibss;
    int attempts = bootrom ? ++self.wtfSent : ++self.ibssSent;
    if (attempts > 2) {
        *error = R114Error(kAMRestoreErrorDFUError, @"The iPod keeps returning to DFU mode after %@.",
                           file.lastPathComponent);
        return NO;
    }
    printf("\n==> DFU: sending %s", file.lastPathComponent.UTF8String);
    NSMutableDictionary *options = [self.firmware restoreOptions];
    options[(__bridge id)kAMRestoreOptionsDFUFile] = file;
    int rc = AMRestorePerformDFURestore(device, (__bridge CFDictionaryRef)options, dfuProgress, NULL);
    if (rc == 0) return YES;
    *error = R114Error(rc, @"Sending %@ failed: %@", file.lastPathComponent, describe(rc));
    return NO;
}

- (BOOL)runRecovery:(AMRecoveryModeDeviceRef)device error:(NSError **)error {
    uint32_t chip = AMRecoveryModeDeviceGetChipID(device), board = AMRecoveryModeDeviceGetBoardID(device);
    if (chip != kChipID || board != kBoardID) {
        *error = R114Error(1, @"Recovery mode reports chip 0x%x, board 0x%x, not a 1st-generation iPod touch. "
                              @"Nothing was written to it.", chip, board);
        return NO;
    }
    self.verified = YES;

    printf("\n==> Recovery: booting the restore ramdisk");
    int rc = AMRestorePerformRecoveryModeRestore(device, (__bridge CFDictionaryRef)[self.firmware restoreOptions],
                                                 recoveryProgress, NULL);
    if (rc == 0) return YES;
    *error = R114Error(rc, @"Booting the ramdisk failed: %@", describe(rc));
    return NO;
}

/// Next device event, or nil with `restoreOSID` set once the ramdisk is reachable.
- (id)nextStage:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (deadline.timeIntervalSinceNow > 0) {
        id device = [self.monitor nextDeviceAtLocation:self.location timeout:1];
        if (device) return device;
        if (self.verified && (self.restoreOSID = FindRestoreOS(self.location, NULL))) return nil;
    }
    return nil;
}

- (BOOL)runRestoreOS:(NSError **)error {
    id owner = CFBridgingRelease(AMRestoreModeDeviceCreate(NULL, self.restoreOSID, self.location));
    AMRestoreModeDeviceRef device = (__bridge AMRestoreModeDeviceRef)owner;
    if (!device) {
        *error = R114Error(1, @"Could not connect to the iPod's restore software. Nothing was erased.");
        return NO;
    }
    printf("\n==> Restore OS: erasing and installing. Do not disconnect the iPod.");
    CFErrorRef cfError = NULL;
    if (AMRestorePerformRestoreModeRestoreWithError(device, (__bridge CFDictionaryRef)[self.firmware restoreOptions],
                                                    restoreProgress, NULL, &cfError)) {
        // The framework can give up early and still report success.
        if (systemImageSent) return YES;
        *error = R114Error(1, @"The framework reported success without installing the system, so the iPod "
                              @"has not been restored. Please check the log.");
        return NO;
    }
    NSError *underlying = CFBridgingRelease(cfError);

    // restored keeps its own log, which usually names the step that failed.
    CFStringRef deviceLog = NULL;
    NSString *saved = @"";
    if (AMRestoreModeDeviceCopyRestoreLog(device, &deviceLog) == 0 && deviceLog) {
        NSString *path = [self.logPath stringByAppendingString:@".device"];
        if ([(__bridge NSString *)deviceLog writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil])
            saved = [NSString stringWithFormat:@"\nDevice log: %@", path];
    }
    if (deviceLog) CFRelease(deviceLog);
    *error = R114Error(underlying.code, @"Installing failed: %@%@", underlying ?: @"no reason given", saved);
    return NO;
}

- (BOOL)run:(NSError **)error {
    self.monitor = [DeviceMonitor new];
    if (![self.monitor start:error]) return NO;
    [self.monitor watchUSBConfiguration];

    id device = [self waitForStart:error];
    if (!device && !self.restoreOSID) return NO;
    if (device) self.location = AMRestorableDeviceGetLocationID((__bridge AMRestorableDeviceRef)device);
    printf("Found a device in %s mode at USB location 0x%08x.\n",
           self.restoreOSID ? "Restore OS" : self.resuming ? "1.x recovery" : "DFU", self.location);
    if (![self confirm]) {
        *error = R114Error(1, @"Cancelled. Nothing was sent to the device.");
        return NO;
    }

    int recoveryPasses = 0;
    while (device) {
        AMRestorableDeviceRef ref = (__bridge AMRestorableDeviceRef)device;
        AMRestorableDeviceState state = AMRestorableDeviceGetState(ref);
        NSTimeInterval timeout = 60;
        BOOL ok = NO;
        if (state == kAMRestorableDeviceStateDFU && !self.verified) {
            id dfu = CFBridgingRelease(AMRestorableDeviceCopyDFUModeDevice(ref));
            ok = dfu ? [self runDFU:(__bridge AMDFUModeDeviceRef)dfu error:error] : YES;
        } else if (state == kAMRestorableDeviceStateRecovery && (self.ibssSent || self.resuming) && ++recoveryPasses <= 2) {
            id recovery = CFBridgingRelease(AMRestorableDeviceCopyRecoveryModeDevice(ref));
            ok = recovery ? [self runRecovery:(__bridge AMRecoveryModeDeviceRef)recovery error:error] : YES;
            timeout = 180; // kernel boot plus NAND setup
        } else if (state == kAMRestorableDeviceStateRestoreOS && self.verified) {
            ok = YES; // picked up through usbmuxd below
        } else {
            *error = R114Error(1, @"The device unexpectedly came back in %s mode.", stateName(state));
        }
        if (!ok) return NO;
        device = [self nextStage:timeout];
    }
    if (self.restoreOSID) return [self runRestoreOS:error];
    *error = R114Error(kAMRestoreErrorUSBDeviceNotResponding, @"The iPod did not reconnect after %s.",
                       self.verified ? "booting the ramdisk" : "the DFU upload");
    return NO;
}
@end

BOOL RunRestore(Firmware *firmware, BOOL skipConfirmation, NSString *logPath, NSError **error) {
    RestoreSession *session = [RestoreSession new];
    session.firmware = firmware;
    session.skipConfirmation = skipConfirmation;
    session.logPath = logPath;
    AMRestoreEnableFileLogging(logPath.fileSystemRepresentation);

    id activity = [NSProcessInfo.processInfo
        beginActivityWithOptions:NSActivityUserInitiated | NSActivityIdleSystemSleepDisabled
                          reason:@"Restoring an iPod"];
    NSError *local = nil;
    BOOL ok = [session run:&local];
    [NSProcessInfo.processInfo endActivity:activity];
    if (error) *error = local;
    putchar('\n');
    return ok;
}
