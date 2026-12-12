# Redmi Note 15 Pro 5G (lapis) — PixelOS 17 display wakeup

An experimental, KSU-free system-image patch for the Redmi Note 15 Pro 5G (`lapis`) running the PixelOS 17 GSI (2026-12-07 build) with the stock vendor display stack.

The init service watches Android wakefulness. When the device transitions from a non-awake state to `Awake`, it checks the Xiaomi display-feature device node and restarts `vendor.displayfeatureaidl-hal`. It does not force screen brightness and does not modify `boot`, `vendor`, or user data.

## Status

The workaround is based on one device test where manually restarting `vendor.displayfeatureaidl-hal` brought the panel back. The image-integrated init service has **not yet been flashed and validated on-device**. Treat it as experimental and keep the original image available for recovery.

This project addresses display wakeup only; it does not fix fingerprint enrollment.

## Build a local image

The repository contains source and a patching script, not a PixelOS image. Obtain the PixelOS 17 GSI separately and review its license and redistribution terms.

Requirements: Linux or WSL, Bash, Python 3, and `e2fsprogs` (`debugfs`, `e2fsck`). The input must be a raw ext4 system image with an optional AVB footer.

```sh
sudo apt-get update
sudo apt-get install e2fsprogs

bash build-image.sh \
  /path/to/PixelOS-17.0-GSI.img \
  /path/to/PixelOS-17.0-GSI-lapis-display-wakeup.img
```

The script refuses to overwrite an existing output or modify the input. It copies only the ext4 filesystem payload, injects the init service and monitor script, runs a read-only filesystem check, and prints the output SHA-256.

### AVB warning

Editing the filesystem invalidates the original AVB hash tree/signature. The generated image intentionally omits the appended AVB data; use it only in a setup where Android Verified Boot verification has already been disabled for the system image. The build script does not change `vbmeta` or flash anything. Do not use this output on a device that still requires the original AVB signature.

## Install / recover

This repository does not flash the image. Follow the device-specific fastbootd procedure you already use for the GSI. Preserve the original image and know how to restore it before testing. If boot fails, restore the original PixelOS system image; the stock `boot` and `vendor` images are not changed by this patch.

## Mechanism

- `system/etc/init/lapis-display-wakeup.rc` starts a long-running init service after `post-fs-data`.
- `system/bin/lapis-display-wakeup.sh` waits for boot completion, creates `/dev/mi_display/disp_feature` from the vendor sysfs major/minor if needed, applies the vendor display-feature SELinux label, and monitors `dumpsys power`.
- On a non-awake → awake transition, the script restarts the display-feature HAL and logs the result to logcat with the `LapisDisplayWakeup` tag.

The service is explicitly assigned the `u:r:init:s0` SELinux context because it must relabel the device node and request an init service restart. Review this privileged, device-specific code before use. No KernelSU module or other root manager is required by the image patch.
