<!--
SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
SPDX-License-Identifier: CC-BY-SA-4.0
-->

# Flashing the Raspberry Pi CM4

Use this procedure to write the `ghaf-power-measurement` NixOS system image to a
Compute Module 4 with onboard eMMC on the official Raspberry Pi CM4 IO Board.
The image boots directly into the configured system.

Flash the CM4 once for initial provisioning, then apply routine system updates
with [deploy-rs](./deploy-rs.md).

**Flashing erases the entire eMMC.** Back up any measurement CSVs and
calibration data you want to keep from `/var/lib/measure-power/` before
reinstalling.

## Build the image

Build from the repository root on a Linux workstation with Nix.

```bash
nix build .#nixosConfigurations.ghaf-power-measurement.config.system.build.sdImage
ls -lh result/sd-image/
```

The build produces a compressed disk image (`.img.zst`). Use an AArch64 builder
or a workstation configured to build AArch64 derivations.

## Expose the eMMC over USB

1. Shut down the CM4 if it is running, then disconnect power from the IO Board.
2. Open the case to access the CM4 IO Board.
3. Fit the jumper across the **J2 pins marked `disable eMMC Boot`**
   (`nRPI_BOOT`).
4. Connect the board's **J11 micro-USB port** to the workstation with a USB data
   cable.
5. Apply power through the board's 12 V barrel jack.

On the workstation, start a shell with `rpiboot` and `zstd`, then expose the
disk.

```bash
nix shell nixpkgs#rpiboot nixpkgs#zstd
sudo rpiboot
lsblk -o NAME,PATH,SIZE,MODEL,TRAN,MOUNTPOINTS
ls -l /dev/disk/by-id/usb-mmcblk*
```

Identify the newly connected USB disk by model and capacity. The 32 GB CM4 shows
up as about 29.1 GiB and may be listed as
`Raspberry Pi multi-function USB device`. If no disk appears, check the jumper,
board power, and USB data cable.
[Raspberry Pi eMMC flashing instructions](https://www.raspberrypi.com/documentation/computers/compute-module.html#flash-an-image-to-a-compute-module)

## Write the image

Set `image` to the exact `.img.zst` file from the build. Set `emmc` to the
verified **whole-disk** path from `/dev/disk/by-id/`. Unmount any mounted
partitions on that disk before writing.

```bash
image=/path/to/system-image.img.zst
emmc=/dev/disk/by-id/usb-mmcblk0_REPLACE_WITH_ACTUAL_ID
```

Decompress the image directly to the eMMC.

```bash
zstd -dc -- "$image" | sudo dd of="$emmc" bs=4M conv=fsync status=progress
```

## Boot and verify

1. Power off the IO Board.
2. **Remove the J2 jumper** and disconnect the micro-USB cable.
3. Connect Ethernet and restore power.

If you see solid red LED and blinking green LED, you should be able to now SSH
in if your user was added to the configuration.

After a reflash that generates a new SSH host key, sign in with a DEVENV key
first. Update the SSH public key in `hosts/machines.nix` and the Pi's age
recipient in `.sops.yaml` using `ssh-to-age` on the new Ed25519 public key.
Run `inv update-sops-files` and deploy the configuration to restore the
measurement account's password login.
