# OpenStick Image Builder
Image builder for MSM8916 based 4G modem dongles

This builder uses the precompiled [kernel](https://pkgs.postmarketos.org/package/v24.06/postmarketos/aarch64/linux-postmarketos-qcom-msm8916) provided by [postmarketOS](https://postmarketos.org/) for Qualcomm MSM8916 devices.

> [!NOTE]
> This branch generates a `debian` image, use the [alpine branch](https://github.com/kinsamanka/OpenStick-Builder/tree/alpine) for an `alpine` image.

## Build Instructions
### Build locally
This has been tested to work on **Ubuntu 22.04**
- clone
  ```shell
  git clone --recurse-submodules https://github.com/kinsamanka/OpenStick-Builder.git
  cd OpenStick-Builder/
  ```
#### Quick
- build
  ```shell
  cd OpenStick-Builder/
  sudo ./build.sh
  ```
#### Detailed
- install dependencies
  ```shell
  sudo scripts/install_deps.sh
  ```
- build hyp and lk2nd

  these custom bootloader allows basic support for `extlinux.conf` file, similar to u-boot and depthcharge.
  ```shell
  sudo scripts/build_hyp_aboot.sh
  ```
- extract Qualcomm firmware

  extracts the bootloader and creates a new partition table that utilizes the full emmc space
  ```shell
  sudo scripts/extract_fw.sh
  ```
- create rootfs using debootstrap
  ```shell
  sudo scripts/debootstrap.sh
  ```

- build gadget-tools
  ```shell
  sudo scripts/build_gt.sh
  ```
- create images
  ```shell
  sudo scripts/build_images.sh
  ```

The generated firmware files will be stored under the `files` directory

### On the cloud using Github Actions
1. Fork this repo
2. Run the [Build workflow](../../actions/workflows/build.yml)
   - click and run ***Run workflow***
   - once the workflow is done, click on the workflow summary and then download the resulting artifact

## Customizations
Edit [`scripts/setup.sh`](scripts/setup.sh) to add/remove packages. Note that this script is running inside the `chroot` environment.

## Firmware Installation
> [!WARNING]  
> The following commands can potentially brick your device, making it unbootable. Proceed with caution and at your own risk!

> [!IMPORTANT]  
> Make sure to perform a backup of the original firmware using the command `edl rf orig_fw.bin`

### Prerequisites
- [EDL](https://github.com/bkerler/edl)
- Android fastboot tool
  ```
  sudo apt install fastboot
  ```

### Steps
- Enter Qualcom EDL mode using this [guide](https://wiki.postmarketos.org/wiki/Zhihe_series_LTE_dongles_(generic-zhihe)#How_to_enter_flash_mode)

  On boards with a button, this is the most reliable way, and the stock firmware often
  ignores `adb reboot edl`:
  1. Unplug the stick.
  2. Hold the button down and plug the stick into the USB port.
  3. Keep holding for a few seconds after plugging in, then release.
  4. Check that it is in EDL mode:
     ```shell
     lsusb | grep 05c6:9008    # Qualcomm HS-USB QDLoader 9008
     ```
     If it does not show up, unplug and try again, holding the button a little longer.
- Backup required partitions

  The following files are required from the original firmware:
  
     - `fsc.bin`
     - `fsg.bin`
     - `modem.bin`
     - `modemst1.bin`
     - `modemst2.bin`
     - `persist.bin`
     - `sec.bin`

  Skip this step if these files are already present
  ```shell
  for n in fsc fsg modem modemst1 modemst2 persist sec; do
      edl r ${n} ${n}.bin
  done
  ```
- Install `aboot`
  ```shell
  edl w aboot aboot.mbn
  ```
- Reboot to fastboot
  ```shell
  edl e boot
  edl reset
  ```
- Flash firmware
  ```shell
  fastboot flash partition gpt_both0.bin
  fastboot flash aboot aboot.mbn
  fastboot flash hyp hyp.mbn
  fastboot flash rpm rpm.mbn
  fastboot flash sbl1 sbl1.mbn
  fastboot flash tz tz.mbn
  fastboot flash boot boot.bin
  fastboot flash rootfs rootfs.bin
  ```
- Restore original partitions
  ```shell
  for n in fsc fsg modem modemst1 modemst2 persist sec; do
      fastboot flash ${n} ${n}.bin
  done
  ```
- Reboot
  ```shell
  fastboot reboot
  ```

### Alternative: flash everything over EDL
If the device never reaches fastboot after `edl e boot` and `edl reset` (it boots the
original Android again), flash every partition over EDL instead:
```shell
# eMMC size in 512-byte sectors, e.g. from the full backup
SECTORS=$(( $(stat -c%s orig_fw.bin) / 512 ))
DRY_RUN=1 scripts/edl_flash.sh files/ <backup_dir> $SECTORS   # review the layout
scripts/edl_flash.sh files/ <backup_dir> $SECTORS
```
The script builds the partition table for the full eMMC, writes each image with
`edl ws` and checks it by reading it back. `rootfs.bin` is a sparse image and is
converted with `simg2img` (`sudo apt install android-sdk-libsparse-utils`).

### Troubleshooting
- **`edl e` does nothing.** On some firehose loaders `edl e <partition>` reports success
  without erasing. Verify with `edl r`, and overwrite with `edl ws` instead.
- **The original Android boots after installing `aboot`.** With `boot` empty, lk1st falls
  back to the old `recovery` partition. Wipe it, or use the EDL-only method above.
- **The device enters EDL (`05c6:9008`) on every power-up after flashing the v0.2 release
  images.** The v0.2 partition table still has a `cdt` partition (later builds drop it,
  see f09298c), and its `sbl1` needs the DragonBoard 410c CDT there. The steps above no
  longer write it, so write the `sbc_1.0_8016.bin` that comes with v0.2, as that
  release's README did:
  ```shell
  fastboot flash cdt sbc_1.0_8016.bin
  ```
  or over EDL, padded to 2048 bytes:
  ```shell
  head -c 2048 /dev/zero > cdt.bin
  dd if=sbc_1.0_8016.bin of=cdt.bin conv=notrunc
  edl w cdt cdt.bin
  ```
  `scripts/edl_flash.sh` does this when the partition table has a `cdt` partition and
  `sbc_1.0_8016.bin` is in the files directory. Builds without `cdt` are not affected.
- **`adb reboot edl` is ignored by the stock firmware.** Hold the board's button while
  plugging the stick in, or go through stock fastboot: `fastboot oem unlock`, boot lk2nd
  from RAM with `fastboot boot lk2nd.img`, then `fastboot oem reboot-edl`.
- Stop ModemManager on the host (`sudo systemctl stop ModemManager`) before using EDL; it
  may claim the device's serial port.

## Post-Install
- Network configuration
  
  | wlan0 | |
  | ----- | ---- |
  | ssid | Openstick |
  | password | openstick |
  | ip addr | 192.168.4.1 |

  | usb0 | |
  | ----- | ---- |
  | ip addr | 192.168.5.1 |

- Default user
  
  | | |
  | ----- | ---- |
  | username | user |
  | password | 1 |
 
- If your device is not based on **UZ801**, modify `/boot/extlinux/extlinux.conf` to use the correct devicetree
  ```shell
  sed -i 's/yiming-uz801v3/<BOARD>/' /boot/extlinux/extlinux.conf
  ```

  where `<BOARD>` is
     - `thwc-uf896` for **UF896** boards
     - `thwc-ufi001c` for **UFIxxx** boards (also works on eSIM variants such as the Melbon UFI stick)
     - `jz01-45-v33` for **JZxxx** boards
     - `fy-mf800` for **MF800** boards

- To maximize the `rootfs` partition
  ```shell
  resize2fs /dev/disk/by-partlabel/rootfs
  ```

- To update the kernel of the `debian` image
  ```shell
  wget -O - http://mirror.postmarketos.org/postmarketos/<branch>/aarch64/linux-postmarketos-qcom-msm8916-<version>.apk \
          | tar xkzf - -C / --exclude=.PKGINFO --exclude=.SIGN* 2>/dev/null
  ```

  Specify the correct `<branch>` and `<version>` values.

- To join an existing Wi-Fi network, take the hotspot down first; it holds `wlan0` and
  scans report `No network with SSID`. Only 2.4 GHz networks are supported.
  ```shell
  nmcli con down hotspot
  nmcli con modify hotspot connection.autoconnect no
  nmcli dev wifi rescan
  nmcli dev wifi connect <SSID> password <PASSWORD>
  ```

- Tailscale: the kernel has no `xt_connmark`, so `tailscaled` warns about connmark in
  iptables mode. Use nftables instead:
  ```shell
  echo 'TS_DEBUG_FIREWALL_MODE=nftables' >> /etc/default/tailscaled
  systemctl restart tailscaled
  ```
  For an exit node or subnet router also enable forwarding
  (`net.ipv4.ip_forward=1`, `net.ipv6.conf.all.forwarding=1`) and load `tun` at boot.

- Low memory: only about 317 MB of RAM is usable. A zram swap device
  (`apt install zram-tools`, `ALGO=zstd`, `SIZE=160` in `/etc/default/zramswap`,
  `vm.swappiness=100`) and disabling the unused `ModemManager` keep it out of OOM.

- Images built before the switch to `dnsmasq-base` (d803b86), such as v0.2, ship the full
  `dnsmasq` package. Its `dnsmasq.service` clashes with NetworkManager's own dnsmasq and
  fails at boot; disable it with `systemctl disable --now dnsmasq`.
