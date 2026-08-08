"""Load one bounded FreeDoom WAD window through the remote USB-Blaster."""

from __future__ import annotations

import os
import sys

import paramiko


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: remote_wad_window.py <absolute-min> <length>")
        return 2
    minimum = int(sys.argv[1], 0)
    length = int(sys.argv[2], 0)
    ps_command = (
        "& 'C:\\FPGA\\intelFPGA_lite\\25.1\\quartus\\bin64\\openocd.exe' "
        f"-c 'set WAD_MIN 0x{minimum:08X}' "
        f"-c 'set WAD_LENGTH 0x{length:08X}' "
        "-f 'C:\\Users\\viva\\de1soc_gpu_gate\\jtag_load_wad_window.cfg'"
    )
    remote_command = (
        'powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "'
        + ps_command + '"'
    )
    client = paramiko.SSHClient()
    client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    client.connect(
        os.environ.get("FPGA_SSH_HOST", "192.168.1.143"),
        username=os.environ.get("FPGA_SSH_USER", "viva"),
        password=os.environ["FPGA_SSH_PASSWORD"],
        timeout=10,
    )
    try:
        _, stdout, stderr = client.exec_command(remote_command, timeout=120)
        output = stdout.read().decode("utf-8", "replace")
        error = stderr.read().decode("utf-8", "replace")
        status = stdout.channel.recv_exit_status()
        important = [
            line for line in (output + "\n" + error).splitlines()
            if "WAD_WINDOW_" in line or "Error:" in line
        ]
        print("\n".join(important))
        return status
    finally:
        client.close()


if __name__ == "__main__":
    raise SystemExit(main())
