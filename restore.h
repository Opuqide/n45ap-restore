#import "firmware.h"
#import <IOKit/IOReturn.h>

typedef NS_ENUM(int, MuxResult) { kMuxNoDevice, kMuxReady, kMuxSwitched, kMuxFailed };

/// Puts a running 1st-generation iPod touch on the USB configuration usbmuxd needs.
MuxResult SelectMuxConfiguration(IOReturn *status);

/// Returns the usbmuxd device ID of a 1st-generation iPod touch running a restore ramdisk,
/// or 0. The model is confirmed with the ramdisk itself. `location` 0 matches any port.
uint32_t FindRestoreOS(uint32_t location, uint32_t *foundLocation);

/// Prints every Apple device the restore framework can currently see.
int ListDevices(void);

/// Works around an SDK bug that blocks all uploads in 1.x recovery mode. In memory only.
BOOL ApplyFrameworkFix(NSError **error);

/// Waits for an S5L8900X device in DFU mode and restores `firmware` to it.
/// Must not be called on the main thread; the main run loop must be running.
BOOL RunRestore(Firmware *firmware, BOOL skipConfirmation, NSString *logPath, NSError **error);
