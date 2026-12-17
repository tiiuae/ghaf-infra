# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  users.users = {
    julien = {
      description = "Julien Malka";
      isNormalUser = true;
      openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID/FdA1KyU7U6K4YicQLLHeBf/1LRlMk7vPa1h1IGsfM julien@darillium"
      ];
      extraGroups = [ "wheel" ];
    };
  };
}
