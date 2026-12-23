# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  config,
  lib,
  modulesPath,
  ...
}:
{
  imports = [
    (modulesPath + "/installer/sd-card/sd-image-aarch64.nix")
  ];

  # The SD image uses U-Boot and extlinux.
  boot.loader.systemd-boot.enable = false;

  # disable bluetooth module, it doesn't work properly
  boot.blacklistedKernelModules = [ "hci_uart" ];

  hardware.deviceTree = {
    name = "broadcom/bcm2711-rpi-cm4-io.dtb";
    filter = "bcm2711-rpi-cm4-io.dtb";

    # Expose header pins 3 and 5 as /dev/i2c-1 when i2c is enabled.
    overlays = lib.optionals config.hardware.i2c.enable [
      {
        name = "cm4-header-i2c";
        dtsText = ''
          /dts-v1/;
          /plugin/;
          / {
            compatible = "raspberrypi,4-compute-module";
          };
          &i2c1 {
            pinctrl-names = "default";
            pinctrl-0 = <&i2c1_gpio2>;
            status = "okay";
          };
          &{/aliases} {
            i2c1 = "/soc/i2c@7e804000";
          };
        '';
      }
    ];
  };
}
