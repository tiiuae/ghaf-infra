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
    ./hardware-configuration.nix
    self.nixosModules.team-devenv
    self.nixosModules.team-testers
  ];

  sops.defaultSopsFile = ./secrets.yaml;

  system.stateVersion = "23.11";
  networking.hostName = "testagent-prod";
  services.testagent = {
    enable = true;
    variant = "prod";
    devices = [
      "lenovo-x1"
      "darter-pro"
      "x1-sec-boot"
      "darter-sec-boot"
    ];
  };
  # The testagent module adds the drain and the post-deploy checks.
  services.scheduled-deployment = {
    enable = true;
    # Ends before the window of hetzci-prod: a restart of the controller
    # while this agent is drained would bring its nodes back online.
    window = "Tue *-*-* 05:00,30:00 UTC";
  };

  # udev rules for test devices serial connections
  services.udev.extraRules = ''
    # Lenovo X1
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTEOH72L", SYMLINK+="ttyX1", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S7MLNS0X532696T", SYMLINK+="ssdX1", MODE="0666", GROUP="dialout"

    # Darter Pro
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTFMF0X0", SYMLINK+="ttyDARTER", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="WKPS6S25431TB05155", SYMLINK+="ssdDARTER", MODE="0666", GROUP="dialout"

    # Darter Pro Secure Boot
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTDMABUO", SYMLINK+="ttyDARTERSB", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="50026B72836E78E0", SYMLINK+="ssdDARTERSB", MODE="0666", GROUP="dialout"

    # Lenovo X1 Secure Boot
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTEOG7I4", SYMLINK+="ttyX1SB", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="50026B72838C560C", SYMLINK+="ssdSecBoot", MODE="0666", GROUP="dialout"

    # Bluetooth Board
    SUBSYSTEM=="tty", ATTRS{idVendor}=="1366", ATTRS{idProduct}=="1061", ATTRS{serial}=="001050288781", ENV{ID_USB_INTERFACE_NUM}=="00", SYMLINK+="ttyBTboard", MODE="0666", GROUP="dialout"

  '';

  # Details of the hardware devices connected to this host
  services.testagent.testConfig =
    let
      location = config.networking.hostName;
    in
    {
      addresses = {
        test_server_ip = "172.18.16.12";
        relay_serial_port = "NONE";
        bluetooth_serial_port = "/dev/ttyBTboard";
        bluetooth_name = "Ghaf Test BT Board Prod";
        LenovoX1-1 = {
          inherit location;
          device_id = "00-ed-ea-96-fb";
          netvm_hostname = "ghaf-3991574267";
          serial_port = "/dev/ttyX1";
          device_ip_address = "172.18.16.66";
          socket_ip_address = "NONE";
          rpi_ip_address = "172.18.16.10";
          plug_type = "NONE";
          switch_bot = "LenovoX1-prod";
          usbhub_serial = "641B6D74";
          ext_drive_by-id = "/dev/ssdX1";
          threads = 20;
        };
        DarterPRO = {
          inherit location;
          device_id = "00-73-2d-3f-92";
          netvm_hostname = "ghaf-1932345234";
          serial_port = "/dev/ttyDARTER";
          device_ip_address = "172.18.16.21";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "DarterPRO-prod";
          usbhub_serial = "A200766F";
          ext_drive_by-id = "/dev/ssdDARTER";
          threads = 16;
        };
        X1-Secure-Boot = {
          inherit location;
          device_id = "00-5e-3c-a5-01";
          netvm_hostname = "ghaf-1581032705";
          serial_port = "/dev/ttyX1SB";
          device_ip_address = "172.18.16.15";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "LenovoSecBoot";
          usbhub_serial = "78493F26";
          ext_drive_by-id = "/dev/ssdSecBoot";
          threads = 20;
        };
        Darter-Secure-Boot = {
          inherit location;
          device_id = "00-b9-63-24-20";
          netvm_hostname = "ghaf-3110282272";
          serial_port = "/dev/ttyDARTERSB";
          device_ip_address = "172.18.16.14";
          socket_ip_address = "NONE";
          plug_type = "NONE";
          switch_bot = "DarterSB-prod";
          usbhub_serial = "FF62140D";
          ext_drive_by-id = "/dev/ssdDARTERSB";
          threads = 16;
        };
      };
    };
}
