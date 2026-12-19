# restore114

Restores iPhone OS 1.1.4 (4A102) to a 1st-generation iPod touch (S5L8900X, n45ap)
using the MobileDevice SDK.

**Status:** works. On 2026-12-19 it restored 1.1.4 to a real 1st-generation iPod touch from an
Apple silicon Mac running macOS 15.7.7, and the iPod booted and was then activated from a Mountain Lion VM.

## Use

    make
    ./restore114 devices
    ./restore114 check   --ipsw iPod1,1_1.1.4_4A102_Restore.ipsw
    ./restore114 restore --ipsw iPod1,1_1.1.4_4A102_Restore.ipsw

`check` never touches a device. `restore` erases the iPod, after you type `ERASE`.
Only Apple's original IPSW is accepted (SHA-1 `c148d1eb1c979bb6434175411d4a372103a4fdd2`).

DFU mode: hold Top and Home for 10 seconds, release Top, keep holding Home for about 15 more.

## Activating afterwards

The restored iPod stops at the activation screen. macOS 15.7.7 saw it but had not paired
with it after a couple of minutes. Passing it through to an OS X Mountain Lion VM worked.

## How it works

    DFU --WTF--> DFU (WTF running) --iBSS--> Recovery --ramdisk--> Restore OS

- **It must start in DFU.** From a newer iBoot, the restore library compares security
  epochs and stops with error 20, "Cannot restore older epoch without using DFU".
- **Each stage is run explicitly** with `AMRestorePerformDFURestore`,
  `AMRestorePerformRecoveryModeRestore` and `AMRestorePerformRestoreModeRestoreWithError`.
- **`IsLegacy` is on and `UpdateBaseband` is off**, which keeps the library away from
  Apple's signing server. This hardware never used personalized firmware.
- **The board is checked** (chip 0x8900, board 2) in recovery mode, before anything is
  erased. The bootrom cannot report it: an iPhone or iPhone 3G in DFU looks the same.

## Why it uses the SDK's framework

The tool loads MobileDevice from the SDK inside Xcode, not the one macOS installs. The
current release (1860.49.2) cannot restore 1.x: its `_AMRUSBInterfaceGetPipes`, used only for
the old 0x1280 recovery mode, returns 0xE00002BC (-536870212) even when it succeeds.

The SDK's copy has a smaller bug: in the same mode it caps uploads at 0 bytes. `sdkfix.m`
corrects that in memory at launch, after checking it is the expected build (905.50.22).

The SDK's binary has no arm64 slice, so the tool is x86_64 and needs Rosetta on Apple
silicon. `shim/openssl` replaces two OpenSSL headers the SDK includes but does not ship.

## Resuming

If a run stops after the iBSS has booted (`devices` shows Recovery, USB 0x1280), run
`restore` again without re-entering DFU.

The same works while the ramdisk is waiting (USB 0x1291), but 1.1.4 reboots by itself after a
few minutes without a connection. The iPod then comes back in its old recovery mode and has to re-enter DFU.

## Reaching the Restore OS

`AMRestorableDevice` drops a Restore OS that reports no ECID, and 1.1.4 reports none. The
tool finds it through usbmuxd, checks that it is `com.apple.mobile.restored` on an N45AP,
and opens it with `AMRestoreModeDeviceCreate`. It speaks protocol 11; the SDK needs 10+.

## USB configuration

A running iPod offers three USB configurations and usbmuxd needs the third. Recent macOS
leaves this model on the first, so the Restore OS is never detected. `usbmux.m` switches it.

## If the iPod is already in WTF mode (0x1227)

macOS keeps a 3.0-era WTF (iBoot-596.24) in `~/Library/iTunes/Device Support` and can
upload it as soon as the iPod enters DFU. The framework expects 1.1.4's own WTF at
0x1222, so 0x1227 means a newer one is running. It takes the whole iBSS upload and then
returns to DFU without booting it (seen on a real iPod), so the tool sends nothing in that
state and waits for 0x1222. Pause the agents, re-enter DFU, restore, then resume them:

    killall -STOP AMPDevicesAgent AMPDeviceDiscoveryAgent MobileDeviceUpdater
    killall -CONT AMPDevicesAgent AMPDeviceDiscoveryAgent MobileDeviceUpdater
