# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0

{
  self,
  config,
  ...
}:
{
  imports = [
    self.nixosModules.scheduled-deployment
    self.nixosModules.testagent
    ../finland.nix
    ./disk-config.nix
    self.nixosModules.team-devenv
    self.nixosModules.team-testers
  ];

  sops.defaultSopsFile = ./secrets.yaml;

  system.stateVersion = "25.11";
  networking.hostName = "testagent-dbg";
  services.testagent = {
    enable = true;
    variant = "dbg";
    devices = [ "orin-nx" ];
  };
  # The testagent module adds hooks when scheduled deployment is enabled.
  services.scheduled-deployment.enable = true;

  boot = {
    kernelModules = [
      "kvm-intel"
      "sg"
    ];
    initrd.availableKernelModules = [
      "xhci_pci"
      "thunderbolt"
      "ahci"
      "nvme"
      "uas"
      "usbhid"
      "sd_mod"
    ];
  };

  services.udev.extraRules = ''
    # Orin NX
    SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="FTD0V63S", SYMLINK+="ttyORINNX1", MODE="0666", GROUP="dialout"
    # SSD-drive
    SUBSYSTEM=="block", KERNEL=="sd[a-z]", ENV{ID_SERIAL_SHORT}=="S6WXNS0W300153T", SYMLINK+="ssdORINNX1", MODE="0666", GROUP="dialout"
  '';

  services.testagent.testConfig =
    let
      location = config.networking.hostName;
    in
    {
      addresses = {
        test_server_ip = "172.18.16.12";
        relay_serial_port = "NONE";
        OrinNX1 = {
          inherit location;
          device_id = "00-82-90-53-d5";
          netvm_hostname = "ghaf-2190496725";
          serial_port = "/dev/ttyORINNX1";
          relay_number = "NONE";
          device_ip_address = "172.18.16.30";
          socket_ip_address = "172.18.16.18";
          plug_type = "TAPOP100v2";
          switch_bot = "NONE";
          usbhub_serial = "92D8AEB7";
          ext_drive_by-id = "/dev/ssdORINNX1";
          threads = 8;
        };
      };
    };
}
