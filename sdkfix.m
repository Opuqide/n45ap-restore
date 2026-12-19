#import "restore.h"
#import <MobileDevice/MobileDevice.h>
#import <MobileDevice/MobileRestore_Private.h>
#import <MobileDevice/AMRestorePrivate.h>
#import <dlfcn.h>
#import <mach/mach.h>

// The SDK's __getMaxFileTransferSize() returns 0 for 1.x recovery mode (USB 0x1280), so
// every upload fails with "iBoot does not support file of this size". For newer devices it
// falls back to 256 MB. Retargeting one branch gives 1.x that same fallback:
//
//     4daf2  xorl %r14d, %r14d        ; size = 0
//     4daf5  movzbl 0x38(%rbx), %eax  ; newer than 1.x?
//     4daf9  cmpl $1, %eax
//     4dafc  jne 4db44                ; no: return 0   ->   jne 4db26: return 0x10000000
//
// Only this process's copy changes; the SDK on disk is not modified.

enum {
    kPerformRecoveryOffset = 0x4c076, // exported, used to find the image and check its version
    kFunctionOffset = 0x4dad1,
    kCodeOffset = 0x4daf2,
    kBranchOffset = 0x4dafd,
    kFallbackSize = 0x10000000,
};

BOOL ApplyFrameworkFix(NSError **error) {
    static const uint8_t expected[] = {0x45, 0x31, 0xf6, 0x0f, 0xb6, 0x43, 0x38, 0x83, 0xf8, 0x01, 0x75, 0x46};
    Dl_info info;
    uint8_t *symbol = (uint8_t *)dlsym(RTLD_DEFAULT, "AMRestorePerformRecoveryModeRestore");
    if (!symbol || !dladdr(symbol, &info) || symbol - (uint8_t *)info.dli_fbase != kPerformRecoveryOffset ||
        memcmp((uint8_t *)info.dli_fbase + kCodeOffset, expected, sizeof expected) != 0) {
        if (error) *error = R114Error(1, @"This is not the MobileDevice SDK build this tool was written for (905.50.22).");
        return NO;
    }
    uint8_t *base = info.dli_fbase, *branch = base + kBranchOffset;
    vm_address_t page = trunc_page((vm_address_t)branch);
    kern_return_t kr = vm_protect(mach_task_self(), page, PAGE_SIZE, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr == KERN_SUCCESS) {
        *branch = 0x28;
        kr = vm_protect(mach_task_self(), page, PAGE_SIZE, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    }
    // The function only reads the flag at 0x38 on this path, so a zeroed stand-in will do.
    uint8_t oldDevice[0x100] = {0};
    if (kr == KERN_SUCCESS && ((uint32_t (*)(void *))(base + kFunctionOffset))(oldDevice) == kFallbackSize) return YES;
    if (error) *error = R114Error(1, @"Could not apply the 1.x upload fix to the SDK framework (%s).",
                                  mach_error_string(kr));
    return NO;
}
