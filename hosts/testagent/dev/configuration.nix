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
    self.nixosModules.scheduled-deployment
    ../finland.nix
    ./disk-config.nix
    self.nixosModules.team-devenv
    self.nixosModules.team-testers
  ];

  sops.defaultSopsFile = ./secrets.yaml;

  system.stateVersion = "23.11";
  networking.hostName = "testagent-dev";
  services.testagent = {
    enable = true;
    tooling.relayboard = true;
    variant = "dev";
    devices = [
      "orin-agx"
      "orin-nx"
      "orin-agx-64"
      "lenovo-x1"
      "darter-pro"
    ];
  };
  # The testagent module adds the drain and the post-deploy checks.
  services.scheduled-deployment.enable = true;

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

  # udev rules for test devices serial connections and SSD-drives
  services.udev.extraRules = ''
    # Orin nx
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTD1BQQS", SYMLINK+="ttyORINNX1", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6XPNS0W606359P", SYMLINK+="ssdORINNX1", MODE="0666", GROUP="dialout"

    # Orin AGX1
    SUBSYSTEM=="tty", KERNEL=="ttyACM[0-9]*", ATTRS{serial}=="TOPO49C47447", ENV{ID_USB_INTERFACE_NUM}=="01", SYMLINK+="ttyAGX1", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6XNNS0W202677W", SYMLINK+="ssdORINAGX1", MODE="0666", GROUP="dialout"

    # Orin AGX64
    SUBSYSTEM=="tty", KERNEL=="ttyACM[0-9]*", ATTRS{serial}=="TOPOB63758F2", ENV{ID_USB_INTERFACE_NUM}=="01", SYMLINK+="ttyAGX64", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6XNNS0W201129V", SYMLINK+="ssdORINAGX64", MODE="0666", GROUP="dialout"

    # Lenovo X1
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTFMF0L2", SYMLINK+="ttyX1", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6XPNS0W606188E", SYMLINK+="ssdX1", MODE="0666", GROUP="dialout"

    # Darter Pro
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTFMF6RS", SYMLINK+="ttyDARTER", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="50026B72838C5549", SYMLINK+="ssdDARTER", MODE="0666", GROUP="dialout"

    # Bluetooth Board
    SUBSYSTEM=="tty", ATTRS{idVendor}=="1366", ATTRS{idProduct}=="1061", ATTRS{serial}=="001050212869", ENV{ID_USB_INTERFACE_NUM}=="00", SYMLINK+="ttyBTboard", MODE="0666", GROUP="dialout"

  '';

  # Details of the hardware devices connected to this host
  services.testagent.testConfig =
    let
      location = config.networking.hostName;
    in
    {
      addresses = {
        test_server_ip = "172.18.16.12";
        relay_serial_port = "/dev/serial/by-id/usb-FTDI_FT232R_USB_UART_A10KYI3B-if00-port0";
        bluetooth_serial_port = "/dev/ttyBTboard";
        bluetooth_name = "Ghaf Test BT Board Dev";
        OrinAGX1 = {
          inherit location;
          device_id = "00-95-cf-ad-34";
          netvm_hostname = "ghaf-2513415476";
          serial_port = "NONE";
          relay_number = 4;
          device_ip_address = "172.18.16.54";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "NONE";
          usbhub_serial = "0x2954223B";
          ext_drive_by-id = "/dev/ssdORINAGX1";
          threads = 12;
        };
        OrinNX1 = {
          inherit location;
          device_id = "00-43-d4-bc-d6";
          netvm_hostname = "ghaf-1138015446";
          serial_port = "/dev/ttyORINNX1";
          relay_number = 3;
          recovery_relay_number = 2;
          device_ip_address = "172.18.16.61";
          socket_ip_address = "NONE";
          rpi_ip_address = "172.18.16.38";
          plug_type = "NONE";
          switch_bot = "NONE";
          usbhub_serial = "0xEE92E4FD";
          ext_drive_by-id = "/dev/ssdORINNX1";
          threads = 8;
        };
        OrinAGX64 = {
          inherit location;
          device_id = "00-5f-be-20-0a";
          netvm_hostname = "ghaf-1606295562";
          relay_number = 1;
          serial_port = "/dev/ttyAGX64";
          device_ip_address = "172.18.16.16";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "NONE";
          usbhub_serial = "0x029CEAF3";
          ext_drive_by-id = "/dev/ssdORINAGX64";
          threads = 12;
        };
        LenovoX1-1 = {
          inherit location;
          device_id = "00-49-a9-48-1f";
          netvm_hostname = "ghaf-1235830815";
          serial_port = "/dev/ttyX1";
          device_ip_address = "172.18.16.17";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "LenovoX1-dev";
          usbhub_serial = "0x99EB9D84";
          ext_drive_by-id = "/dev/ssdX1";
          threads = 20;
        };
        DarterPRO = {
          inherit location;
          device_id = "00-c1-97-41-c8";
          netvm_hostname = "ghaf-3247915464";
          serial_port = "/dev/ttyDARTER";
          device_ip_address = "172.18.16.52";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "DarterPRO-dev";
          usbhub_serial = "0x21AED8C1";
          ext_drive_by-id = "/dev/ssdDARTER";
          threads = 16;
        };
      };
    };
}
