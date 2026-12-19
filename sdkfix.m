#import "restore.h"
#import <MobileDevice/MobileDevice.h>
#import <MobileDevice/MobileRestore_Private.h>
#import <MobileDevice/AMRestorePrivate.h>
#import <dlfcn.h>
#import <mach/mach.h>

// Two SDK bugs get in the way of 1.x. Only this process's copy of the framework is
// changed; the SDK on disk is not modified.
//
// 1. __getMaxFileTransferSize() returns 0 for 1.x recovery mode (USB 0x1280), so every
//    upload fails with "iBoot does not support file of this size". Newer devices fall back
//    to 256 MB. Retargeting one branch gives 1.x that same fallback:
//
//      4daf2  xorl %r14d, %r14d        ; size = 0
//      4daf5  movzbl 0x38(%rbx), %eax  ; newer than 1.x?
//      4daf9  cmpl $1, %eax
//      4dafc  jne 4db44                ; no: return 0   ->   jne 4db26: return 0x10000000
//
// 2. AMRestorePerformRestoreModeRestoreWithError() asks the ramdisk for its board name, to
//    look up partition padding. Restore protocol 10 (1.1 to 1.1.2) cannot be asked, and the
//    framework then gives up before the install but still reports success. Skipping the test
//    takes the path for "no padding in this bundle", true of every 1.1.x IPSW. The lookup
//    does not use the board name when the bundle has no padding:
//
//      3d6a1  callq _AMRestoreModeDeviceCopyBoardConfig
//      3d6a6  testq %rax, %rax
//      3d6a9  je 3d6dd                 ; no board name: give up   ->   nop

typedef struct {
    size_t offset, length; // expected original code
    uint8_t original[12];
    size_t patchOffset, patchLength;
    uint8_t patch[2];
} Patch;

static const Patch kPatches[] = {
    {0x4daf2, 12, {0x45, 0x31, 0xf6, 0x0f, 0xb6, 0x43, 0x38, 0x83, 0xf8, 0x01, 0x75, 0x46}, 0x4dafd, 1, {0x28}},
    {0x3d6a6, 11, {0x48, 0x85, 0xc0, 0x74, 0x32, 0x48, 0x89, 0xc7, 0x48, 0x89, 0xbd}, 0x3d6a9, 2, {0x90, 0x90}},
};
#define kPatchCount (sizeof kPatches / sizeof *kPatches)

enum {
    kPerformRecoveryOffset = 0x4c076, // exported, used to find the image and check its version
    kMaxSizeFunctionOffset = 0x4dad1,
    kFallbackSize = 0x10000000,
};

static kern_return_t apply(uint8_t *base, const Patch *patch) {
    uint8_t *target = base + patch->patchOffset;
    vm_address_t page = trunc_page((vm_address_t)target);
    vm_size_t size = round_page((vm_address_t)target + patch->patchLength) - page;
    kern_return_t kr = vm_protect(mach_task_self(), page, size, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) return kr;
    memcpy(target, patch->patch, patch->patchLength);
    return vm_protect(mach_task_self(), page, size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
}

BOOL ApplyFrameworkFix(NSError **error) {
    Dl_info info;
    uint8_t *symbol = (uint8_t *)dlsym(RTLD_DEFAULT, "AMRestorePerformRecoveryModeRestore");
    BOOL known = symbol && dladdr(symbol, &info) && symbol - (uint8_t *)info.dli_fbase == kPerformRecoveryOffset;
    uint8_t *base = known ? info.dli_fbase : NULL;
    for (size_t i = 0; known && i < kPatchCount; i++)
        known = memcmp(base + kPatches[i].offset, kPatches[i].original, kPatches[i].length) == 0;
    if (!known) {
        if (error) *error = R114Error(1, @"This is not the MobileDevice SDK build this tool was written for (905.50.22).");
        return NO;
    }
    kern_return_t kr = KERN_SUCCESS;
    for (size_t i = 0; kr == KERN_SUCCESS && i < kPatchCount; i++) kr = apply(base, &kPatches[i]);
    // The function only reads the flag at 0x38 on this path, so a zeroed stand-in will do.
    uint8_t oldDevice[0x100] = {0};
    if (kr == KERN_SUCCESS &&
        ((uint32_t (*)(void *))(base + kMaxSizeFunctionOffset))(oldDevice) == kFallbackSize) return YES;
    if (error) *error = R114Error(1, @"Could not apply the 1.x fixes to the SDK framework (%s).", mach_error_string(kr));
    return NO;
}
