#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2010 DFRobot Co.Ltd
# SPDX-FileCopyrightText: 2022-2026 Technology Innovation Institute (TII)
# SPDX-License-Identifier: Apache-2.0 AND MIT
#
# Derived from DFRobot's INA219 Python example:
# https://github.com/DFRobot/DFRobot_INA219/blob/master/Python/RespberryPi/examples/get_voltage_current_power/get_voltage_current_power.py
# Original portions: MIT; TII modifications: Apache-2.0.
"""Record DFRobot SEN0291 measurements"""

import argparse
import csv
import fcntl
import os
import socket
import time
from datetime import UTC, datetime
from pathlib import Path
from statistics import mean
from tempfile import TemporaryDirectory

# Nix installs the pinned upstream module into the application environment.
from DFRobot_INA219 import INA219  # pylint: disable=import-error

STATE_DIR = Path("/var/lib/measure-power")
CALIBRATION = STATE_DIR / "calibration"
ADDRESS = INA219.INA219_I2C_ADDRESS4
BUS = 1


def apply_calibration(meter, sensor_ma, reference_ma):
    """Validate the ratio before the driver masks the calibration register."""
    if not (
        sensor_ma > 0
        and reference_ma > 0
        and 2 <= 4096 * (reference_ma / sensor_ma) < 65536
    ):
        raise ValueError("Invalid calibration: check the load and both currents in mA")
    meter.linear_cal(sensor_ma, reference_ma)
    time.sleep(0.01)  # Allow the first conversion to complete.


def read_current(meter):
    """Average one second of current readings in mA."""
    readings = []
    for _ in range(100):
        readings.append(meter.get_current_mA())
        time.sleep(0.01)
    return mean(readings)


def measure(meter, args):
    """Use a fresh unity baseline for calibration, even on a previously calibrated Pi."""
    if args.calibrate is not None:
        apply_calibration(meter, 1000, 1000)
        sensor_ma = read_current(meter)
        apply_calibration(meter, sensor_ma, args.calibrate)
        with TemporaryDirectory(dir=STATE_DIR) as directory:
            pending = Path(directory) / "calibration"
            pending.write_text(f"{sensor_ma} {args.calibrate}\n")
            pending.replace(CALIBRATION)
        print(
            f"Saved calibration: {sensor_ma:g} mA measured, {args.calibrate:g} mA reference"
        )
        return

    try:
        sensor_ma, reference_ma = map(float, CALIBRATION.read_text().split())
    except FileNotFoundError:
        sensor_ma = reference_ma = 1000
    apply_calibration(meter, sensor_ma, reference_ma)
    if args.current:
        print(f"{read_current(meter):.2f} mA")
        return

    path = STATE_DIR / args.output
    if path.resolve() == CALIBRATION:
        raise ValueError("The calibration file is reserved")
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8", newline="") as output:
        record(meter, output, args.duration)


def record(meter, output, duration):
    """Append one UTC row per second in the format expected by ParsePowerData."""
    writer = csv.writer(output)
    if output.tell() == 0:
        writer.writerow(["time", "freq", "power"])
        output.flush()
    if address := os.environ.get("NOTIFY_SOCKET"):
        if address.startswith("@"):
            address = "\0" + address[1:]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notify:
            notify.sendto(b"READY=1", address)
    start = time.monotonic()
    for second in range(1, duration + 1):
        deadline = start + second
        total = count = 0
        while time.monotonic() < deadline:
            total += meter.get_power_mW()
            count += 1
        if not count:
            raise OSError("Missed measurement interval")
        timestamp = datetime.now(UTC).strftime("%Y-%m-%d %H:%M:%S")
        writer.writerow([timestamp, count, total / count])
        output.flush()


def main():
    """Run a bounded measurement and report device and file errors to stderr."""
    parser = argparse.ArgumentParser(
        description="Record one-second averages of SEN0291 power in milliwatts.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "-d", "--duration", type=int, default=200, help="seconds to record"
    )
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=STATE_DIR / "power_data.csv",
        help=f"CSV path to append to, relative paths use {STATE_DIR}",
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--calibrate",
        type=float,
        metavar="REFERENCE_MA",
        help="save a correction using a steady load and its reference current in mA",
    )
    mode.add_argument(
        "--current",
        action="store_true",
        help="print mean current in mA over one second",
    )
    args = parser.parse_args()
    if args.duration < 1:
        parser.error("--duration must be positive")
    try:
        with open(f"/dev/i2c-{BUS}", "rb") as device:
            try:
                fcntl.flock(device, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                parser.exit(1, "The meter is already recording\n")
            meter = INA219(BUS, ADDRESS)
            if not meter.begin():
                raise OSError("INA219 initialization failed")
            measure(meter, args)
    except (OSError, ValueError) as error:
        parser.exit(
            1, f"Measurement failed (I2C bus {BUS}, address {ADDRESS:#x}): {error}\n"
        )


if __name__ == "__main__":
    main()
