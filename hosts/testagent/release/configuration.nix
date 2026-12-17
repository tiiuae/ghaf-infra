# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  self,
  config,
  ...
}:
{
  imports = [
    self.nixosModules.testagent
    self.nixosModules.team-release-operators
    ../finland.nix
    ./disk-config.nix
  ];

  disabledModules = [
    ../../../users/teams/devenv.nix
    ../../../users/teams/testers.nix
  ];

  sops.defaultSopsFile = ./secrets.yaml;

  system.stateVersion = "23.11";
  networking.hostName = "testagent-release";
  services.testagent = {
    enable = true;
    tooling.relayboard = true;
    variant = "release";
    devices = [
      "orin-agx"
      "orin-nx"
      "lenovo-x1"
      "darter-pro"
    ];
  };

  boot.initrd.availableKernelModules = [
    "vmd"
    "xhci_pci"
    "ahci"
    "nvme"
    "usbhid"
    "usb_storage"
    "sd_mod"
    "sr_mod"
    "rtsx_pci_sdmmc"
  ];
  boot.kernelModules = [
    "kvm-intel"
    "sg"
  ];

  # udev rules for test devices serial connections
  services.udev.extraRules = ''
    # Orin nx
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTCY4MM2", SYMLINK+="ttyORINNX1"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6WXNS0W300212M", SYMLINK+="ssdORINNX1", MODE="0666", GROUP="dialout"

    # Orin agx
    SUBSYSTEM=="tty", KERNEL=="ttyACM[0-9]*", ATTRS{serial}=="TOPO86B63C37", ENV{ID_USB_INTERFACE_NUM}=="01", SYMLINK+="ttyAGX1", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6WYNS0W402363J", SYMLINK+="ssdORINAGX1", MODE="0666", GROUP="dialout"

    # Orin AGX64
    SUBSYSTEM=="tty", KERNEL=="ttyACM[0-9]*", ATTRS{serial}=="TOPO195F768E", ENV{ID_USB_INTERFACE_NUM}=="01", SYMLINK+="ttyAGX64", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S5T4NJ0NB10775R", SYMLINK+="ssdORINAGX64", MODE="0666", GROUP="dialout"

    # Lenovo X1
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTDMABO5", SYMLINK+="ttyX1", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6XNNS0W500889K", SYMLINK+="ssdX1", MODE="0666", GROUP="dialout"

    # Darter Pro
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTDMABJH", SYMLINK+="ttyDARTER", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="50026B72838C5558", SYMLINK+="ssdDARTER", MODE="0666", GROUP="dialout"

    # Bluetooth Board
    SUBSYSTEM=="tty", ATTRS{idVendor}=="1366", ATTRS{idProduct}=="1061", ATTRS{serial}=="001050253656", ENV{ID_USB_INTERFACE_NUM}=="00", SYMLINK+="ttyBTboard", MODE="0666", GROUP="dialout"

  '';

  # Details of the hardware devices connected to this host
  services.testagent.testConfig =
    let
      location = config.networking.hostName;
    in
    {
      addresses = {
        test_server_ip = "172.18.16.12";
        relay_serial_port = "/dev/serial/by-id/usb-FTDI_FT232R_USB_UART_A10KZMAN-if00-port0";
        bluetooth_serial_port = "/dev/ttyBTboard";
        bluetooth_name = "Ghaf Test BT Board Release";
        OrinAGX1 = {
          inherit location;
          device_id = "00-34-06-e3-0d";
          netvm_hostname = "ghaf-0872866573";
          serial_port = "/dev/ttyAGX1";
          relay_number = 2;
          device_ip_address = "172.18.16.51";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "NONE";
          usbhub_serial = "EBBBCDD4";
          ext_drive_by-id = "/dev/ssdORINAGX1";
          threads = 12;
        };
        LenovoX1-1 = {
          inherit location;
          device_id = "00-29-66-d5-30";
          netvm_hostname = "ghaf-0694605104";
          serial_port = "/dev/ttyX1";
          device_ip_address = "172.18.16.64";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "LenovoX1-release";
          usbhub_serial = "5F166079";
          ext_drive_by-id = "/dev/ssdX1";
          threads = 20;
        };
        OrinNX1 = {
          inherit location;
          device_id = "00-68-f8-26-3b";
          netvm_hostname = "ghaf-1761093179";
          serial_port = "/dev/ttyORINNX1";
          relay_number = 3;
          recovery_relay_number = 4;
          device_ip_address = "172.18.16.46";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "NONE";
          usbhub_serial = "8CC6B0A9";
          ext_drive_by-id = "/dev/ssdORINNX1";
          threads = 8;
        };
        DarterPRO = {
          inherit location;
          device_id = "00-d3-8a-29-b3";
          netvm_hostname = "ghaf-3549047219";
          serial_port = "/dev/ttyDARTER";
          device_ip_address = "172.18.16.42";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "DarterPRO-rel";
          usbhub_serial = "7F4E3821";
          ext_drive_by-id = "/dev/ssdDARTER";
          threads = 16;
        };
      };
    };
}
