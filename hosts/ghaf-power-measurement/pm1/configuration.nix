# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  imports = [ ../shared.nix ];

  networking.hostName = "ghaf-power-measurement-1";
  system.stateVersion = "26.11";
}
