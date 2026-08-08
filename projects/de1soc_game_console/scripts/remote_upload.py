"""Upload explicit project artifacts to the DE1-SoC JTAG host over SFTP."""

from __future__ import annotations

import os
import pathlib
import sys

import paramiko


def main() -> int:
    if len(sys.argv) < 3 or len(sys.argv[1:]) % 2:
        print("usage: remote_upload.py <local> <remote> [<local> <remote> ...]", file=sys.stderr)
        return 2

    client = paramiko.SSHClient()
    client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    client.connect(
        os.environ.get("FPGA_SSH_HOST", "192.168.1.143"),
        username=os.environ.get("FPGA_SSH_USER", "viva"),
        password=os.environ["FPGA_SSH_PASSWORD"],
        timeout=10,
    )
    sftp = client.open_sftp()
    try:
        args = iter(sys.argv[1:])
        for local_text, remote_text in zip(args, args):
            local = pathlib.Path(local_text).resolve(strict=True)
            sftp.put(str(local), remote_text)
            print(f"uploaded {local.name} -> {remote_text}")
    finally:
        sftp.close()
        client.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
