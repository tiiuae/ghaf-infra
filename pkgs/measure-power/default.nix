# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  fetchurl,
  lib,
  python3Packages,
  systemd,
  writeShellApplication,
}:
let
  # the DFRobot python library
  driver = fetchurl {
    url = "https://raw.githubusercontent.com/DFRobot/DFRobot_INA219/804e82702ff852bb549e88178f8c0ae76bfe2739/Python/RespberryPi/DFRobot_INA219.py";
    hash = "sha256-LwQfubCQ+gl3GAjlB9IizPXkxO4m40zm49byJgvYPvc=";
  };

  # power measurement script
  recorder = python3Packages.buildPythonApplication {
    pname = "measure-power";
    version = "0.1.0";
    format = "other";
    # This is a standalone script, not a Python project with package metadata.
    dontCheckPythonMetadata = true;
    src = ./src;
    dependencies = [ python3Packages.i2c-tools ];

    installPhase = ''
      install -Dm644 ${driver} "$out/${python3Packages.python.sitePackages}/DFRobot_INA219.py"
      install -Dm755 measure_power.py "$out/bin/measure-power"
    '';

    pythonImportsCheck = [ "DFRobot_INA219" ];
    meta = {
      mainProgram = "measure-power";
      license = with lib.licenses; [
        asl20
        mit
      ];
    };
  };
in
# Shell script wrapper over running the recorder as systemd service
writeShellApplication {
  name = "measure-power";
  runtimeInputs = [ systemd ];
  inherit (recorder) meta;

  text = ''
    unit=measure-power-test.service

    case "''${1:-}" in
      start)
        shift
        exec systemd-run --user --collect --unit="$unit" --property=Type=notify \
          ${lib.getExe recorder} "$@"
        ;;
      stop|status)
        if [[ $# != 1 ]]; then
          printf 'Usage: measure-power %s\n' "$1" >&2
          exit 2
        fi
        if [[ $1 == stop ]]; then
          exec systemctl --user stop "$unit"
        fi
        exec systemctl --user is-active "$unit"
        ;;
      -h|--help)
        printf '%s\n' 'Background recording commands' \
          '  measure-power start [--duration SECONDS] [--output FILE]' \
          '  measure-power stop' \
          '  measure-power status' ""
        ;;
    esac

    exec ${lib.getExe recorder} "$@"
  '';
}
