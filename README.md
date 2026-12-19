> [!CAUTION]
> This program uses the **MobileDevice** framework, and using it improperly is **EXTREMELY DANGEROUS**, and can result in your device either being **BRICKED** or **PARTIALLY FUNCTIONAL**. You will also need to supply your own MobileDevice SDK, because attempting to obtain them through unauthorized means is **ILLEGAL** and can result in legal and civil liability toward you. **YOU ARE RESPONSIBLE FOR YOUR OWN DAMAGES**.

# restore114

Restores iPhone OS 1.1 to 1.1.5 to a 1st-generation iPod touch (S5L8900X, n45ap) using the MobileDevice SDK. Generated using Claude Opus 5.5.

| Version | Build | Restore protocol |
|---|---|---|
| 1.1   | 3A101a | 10 |
| 1.1.1 | 3A110a | 10 |
| 1.1.2 | 3B48b  | 10 |
| 1.1.3 | 4A93   | 11 |
| 1.1.4 | 4A102  | 11 |
| 1.1.5 | 4B1    | 11 |

**Status:** all six were restored to a real 1st-generation iPod touch on 2026-12-19, from an
Apple silicon Mac running macOS 15.7.7.

Expect about a minute and a half at "Waiting for NAND". Only 1.1.4 skipped it, and its ramdisk
had already been running on the iPod during an earlier attempt.

## Use

    make
    ./restore114 devices
    ./restore114 check   --ipsw iPod1,1_1.1.4_4A102_Restore.ipsw
    ./restore114 restore --ipsw iPod1,1_1.1.4_4A102_Restore.ipsw

Verification of your IPSWs are checked against the list of checksums supplied in [firmware.m](https://github.com/Opuqide/n45ap-restore/blob/main/firmware.m):
| Version | Build | Checksum |
|---|---|---|
| 1.1   | 3A101a | `9b0d83c7f8b4328174a3f31e0e93f60e591ae143` |
| 1.1.1 | 3A110a | `84bbc6ea8bf29745195bc9926c1874f7c2a36f32` |
| 1.1.2 | 3B48b  | `108d8ffe9ea75e61cd5e57170ad388b7fa00d923` |
| 1.1.3 | 4A93   | `8dca23eec69d5ae58fbf3d4a23276e46cbb2e3c6` |
| 1.1.4 | 4A102  | `c148d1eb1c979bb6434175411d4a372103a4fdd2` |
| 1.1.5 | 4B1    | `1b818911316e4248ee01d3ec67f9d39afc3db240` |

## Post-Restore Activation
After the iPod touch is restored, the device will reboot, and reach the "Connect to iTunes" screen. If your iPod shows a battery icon on the top right corner of the screen, you've reached the activation screen. Otherwise, you may need to try and restore your device again.
<p align="left">
  <img src="readme_media/ipod.png" alt="iPod touch on iTunes Activation" width="320">
</p>

The restored iPod stops at the activation screen. However, modern macOS builds will not show the device, because of iPhone OS 1.X using outdated communication standards. If your iPod is not showing, check to make sure your device is properly connected and the connectors are snug. Otherwise, the software you're using is not compatible with talking to iPhone OS 1.X.

It is best recommended to use an older Mac or Windows PC to attempt activation.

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

The SDK's copy has two smaller bugs. `sdkfix.m` corrects both in memory at launch, after
checking it is the expected build (905.50.22):

- It caps uploads to 1.x recovery mode at 0 bytes.
- It asks the ramdisk for its board name, which protocol 10 (1.1 to 1.1.2) cannot answer. It
  then stops before the install and still reports success. As a safeguard, the tool only
  reports success itself once the system image has been sent.

The SDK's binary has no arm64 slice, so the tool is x86_64 and needs Rosetta on Apple
silicon. `shim/openssl` replaces two OpenSSL headers the SDK includes but does not ship.

## Resuming

If a run stops after the iBSS has booted (`devices` shows Recovery, USB 0x1280), run
`restore` again for the same version without re-entering DFU.

The same works while the ramdisk is waiting (USB 0x1291), but 1.1.4 reboots by itself after a
few minutes without a connection. The iPod then comes back in its old recovery mode and has
to re-enter DFU. The ramdisk does not say which version it belongs to, so the tool asks you
to check.

## Reaching the Restore OS

`AMRestorableDevice` drops a Restore OS that reports no ECID, and 1.x reports none. The
tool finds it through usbmuxd, checks that it is `com.apple.mobile.restored` on an N45AP,
and opens it with `AMRestoreModeDeviceCreate`. The SDK needs protocol 10 or later.

## USB configuration

A running iPod offers three USB configurations and usbmuxd needs the third. Recent macOS
leaves this model on the first, so the Restore OS is never detected. `usbmux.m` switches it.

## macOS's device agents

`restore` suspends AMPDevicesAgent, AMPDeviceDiscoveryAgent and MobileDeviceUpdater while it
runs, because they upload a newer WTF to an iPod in DFU. They are suspended, not killed:
launchd restarts a killed agent. A helper process resumes them when the tool exits for any
reason, including a crash or a force-kill. To resume them by hand:

    killall -CONT AMPDevicesAgent AMPDeviceDiscoveryAgent MobileDeviceUpdater

## If the iPod is already in WTF mode (0x1227)

macOS keeps a 3.0-era WTF (iBoot-596.24) in `~/Library/iTunes/Device Support` and can
upload it as soon as the iPod enters DFU. The framework expects the IPSW's own WTF at
0x1222, so 0x1227 means a newer one is running. It takes the whole iBSS upload and then
returns to DFU without booting it (seen on a real iPod), so the tool sends nothing in that
state and waits for 0x1222. Re-enter DFU while it waits.
