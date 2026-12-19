> [!CAUTION]
> Using the MobileDevice framework is **EXTREMELY DANGEROUS** and can result in your device either being **BRICKED** or **PARTIALLY FUNCTIONAL**. While using this program, please remember that **YOU ARE RESPONSIBLE FOR YOUR OWN USAGE**.

# restore114

`restore114` allows you to restore an iPod touch to iPhone OS 1.1.4 (4A102). It utilizes the `MobileDevice` private framework to perform the restore, because iPhone OS 1.X does not use SHSH blobs.

## Use

    make
    ./restore114 devices
    ./restore114 check   --ipsw iPod1,1_1.1.4_4A102_Restore.ipsw
    ./restore114 restore --ipsw iPod1,1_1.1.4_4A102_Restore.ipsw

`check` never touches a device. `restore` erases the iPod, after you type `ERASE`.
Only Apple's original IPSW is accepted (SHA-1 `c148d1eb1c979bb6434175411d4a372103a4fdd2`).

DFU mode: hold Top and Home for 10 seconds, release Top, keep holding Home for about 15 more.

## Post-Restore Activation
After the iPod has been restored, you will need an old version of iTunes to activate the device.

### Activation Results from Rep. Owner
Machine: OS X Mountain Lion VM
Activated: YES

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

## Why use MobileDevice?
MobileDevice provides more flexibility and is official, rather than use libimobiledevice.

**Please note, you will need to supply your own MobileDevice SDK. Showing links to obtaining them through unauthorized methods will not be accepted.**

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
