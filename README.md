# YARP Recovery — POCO F9 Ultra (`songyuan`)

[![Build YARP Recovery](https://github.com/rakarizaldy-id/android_device_xiaomi_songyuan-recovery/actions/workflows/build.yml/badge.svg)](https://github.com/rakarizaldy-id/android_device_xiaomi_songyuan-recovery/actions/workflows/build.yml)
![Android](https://img.shields.io/badge/Android-16%20(twrp--16.0)-blue)
![License](https://img.shields.io/badge/License-Apache--2.0-green)

Device tree for building **YARP Recovery (`twrp-16.0`)** for **POCO F9 Ultra (`songyuan`)**.

## Device Specifications

| Feature | Specification |
| --- | --- |
| **Device** | POCO F9 Ultra |
| **Codename** | `songyuan` |
| **Chipset** | Qualcomm Snapdragon 8 Elite Gen 5 (`SM8850` / `canoe`) |
| **Architecture** | ARM64 (`armv8-a` / Oryon) |
| **Display** | `1200 x 2608` AMOLED (`120 Hz`, `480 dpi`) |
| **Touchscreen** | FocalTech (`focaltech_touch_3685g_1`) |
| **Partition Layout** | Virtual A/B (dedicated `recovery` v4, ramdisk-only, `100 MiB`) |
| **Stock Base Blobs** | `OS3.0.305.0.WGNIDXM` (Android 16) |

## Installation

> [!WARNING]
> Ensure your bootloader is unlocked and always back up your stock `recovery.img` before flashing.

```bash
fastboot flash recovery YARP-twrp16-songyuan-<version>-recovery.img
fastboot reboot recovery
```

For HyperOS 3/4+, AOSP, or Port ROM updates, flash `YARP-twrp16-songyuan-<version>-installer.zip` directly in recovery before rebooting so the installed ROM's `boot`, `init_boot`, and `vendor_boot` partitions stay untouched.

To restore stock recovery:

```bash
fastboot flash recovery recovery_stock.img
fastboot reboot
```

## Credits & License

- **[TWRP-Test / YARP](https://github.com/TWRP-Test)** & **AOSP**
- **[EkinStrop / JohnTheFarm3r](https://github.com/EkinStrop/twrp_device_xiaomi_nezha)** (SM8850 recovery reference)
- Licensed under the **Apache License 2.0** — see [`LICENSE`](LICENSE).
