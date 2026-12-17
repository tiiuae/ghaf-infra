# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  self,
  config,
  ...
}:
{
  imports = [
    self.nixosModules.testagent
    self.nixosModules.scheduled-deployment
    ../finland.nix
    ./disk-config.nix
    self.nixosModules.team-devenv
    self.nixosModules.team-testers
  ];

  sops.defaultSopsFile = ./secrets.yaml;

  boot = {
    kernelModules = [ "kvm-intel" ];
    initrd.availableKernelModules = [
      "xhci_pci"
      "ahci"
      "usbhid"
      "usb_storage"
      "sd_mod"
      "rtsx_pci_sdmmc"
    ];
  };

  system.stateVersion = "26.11";
  networking.hostName = "testagent3-prod";
  services.testagent = {
    enable = true;
    tooling.relayboard = true;
    # Secure Boot labels do not match the module's orin-* tooling default.
    tooling.jetson.enable = true;
    variant = "prod";
    devices = [
      "nx-sec-boot"
      "agx-sec-boot"
    ];
  };
  # The testagent module adds the drain and the post-deploy checks.
  services.scheduled-deployment = {
    enable = true;
    # Ends before the window of hetzci-prod.
    window = "Tue *-*-* 05:00,30:00 UTC";
  };

  # udev rules for test devices serial connections
  services.udev.extraRules = ''
    # Orin NX Secure Boot
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTC8QBAP", SYMLINK+="ttyOrinNXSB", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="WKPS6S25431TB17430", SYMLINK+="ssdOrinNXSB", MODE="0666", GROUP="dialout"

    # Orin AGX Secure Boot
    SUBSYSTEM=="tty", KERNEL=="ttyACM[0-9]*", ATTRS{serial}=="TOPOB8B3AC23", ENV{ID_USB_INTERFACE_NUM}=="01", SYMLINK+="ttyOrinAGXSB", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="WKPS6S25431TB17184", SYMLINK+="ssdOrinAGXSB", MODE="0666", GROUP="dialout"
  '';

  # Details of the hardware devices connected to this host
  services.testagent.testConfig =
    let
      location = config.networking.hostName;
    in
    {
      addresses = {
        test_server_ip = "172.18.16.12";
        relay_serial_port = "/dev/serial/by-id/usb-FTDI_FT232R_USB_UART_B001GGMF-if00-port0";
        relay_channels = 8;
        NX-Secure-Boot = {
          inherit location;
          device_id = "00-60-d9-33-ae";
          netvm_hostname = "ghaf-1624847278";
          serial_port = "/dev/ttyOrinNXSB";
          relay_number = 2;
          recovery_relay_number = 8;
          device_ip_address = "172.18.16.23";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "NONE";
          usbhub_serial = "DC72041D";
          ext_drive_by-id = "/dev/ssdOrinNXSB";
          threads = 8;
        };
        AGX-Secure-Boot = {
          inherit location;
          device_id = "00-5e-1b-12-c1";
          netvm_hostname = "ghaf-1578832577";
          serial_port = "/dev/ttyOrinAGXSB";
          relay_number = 1;
          device_ip_address = "172.18.16.28";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "NONE";
          usbhub_serial = "AB04726B";
          ext_drive_by-id = "/dev/ssdOrinAGXSB";
          threads = 12;
        };
      };
    };
}
