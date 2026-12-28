# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{ python3Packages, ... }:
python3Packages.buildPythonApplication rec {
  pname = "nethsm-exporter";
  version = "0.1.0";
  format = "other";
  # This is a standalone script, not a Python project with package metadata.
  dontCheckPythonMetadata = true;

  src = ./src;

  propagatedBuildInputs = with python3Packages; [
    prometheus-client
    loguru
    requests
  ];

  installPhase = ''
    install -Dm755 nethsm_exporter.py "$out/bin/${pname}"
  '';

  meta.mainProgram = pname;
}
