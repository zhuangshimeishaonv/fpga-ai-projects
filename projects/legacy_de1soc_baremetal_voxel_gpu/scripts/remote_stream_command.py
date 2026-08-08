"""Run one remote command while continuously draining both SSH streams."""

from __future__ import annotations

import os
import select
import sys

import paramiko


def main() -> int:
    command = (sys.argv[1] if len(sys.argv) == 2
               else os.environ.get("FPGA_REMOTE_COMMAND"))
    if not command:
        print("usage: remote_stream_command.py <remote-command>", file=sys.stderr)
        return 2

    client = paramiko.SSHClient()
    client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    client.connect(
        os.environ.get("FPGA_SSH_HOST", "192.168.1.143"),
        username=os.environ.get("FPGA_SSH_USER", "viva"),
        password=os.environ["FPGA_SSH_PASSWORD"],
        timeout=10,
    )
    transport = client.get_transport()
    assert transport is not None
    channel = transport.open_session()
    channel.exec_command(command)
    try:
        while not channel.exit_status_ready():
            readable, _, _ = select.select([channel], [], [], 1.0)
            if not readable:
                continue
            if channel.recv_ready():
                sys.stdout.buffer.write(channel.recv(65536))
                sys.stdout.buffer.flush()
            if channel.recv_stderr_ready():
                sys.stderr.buffer.write(channel.recv_stderr(65536))
                sys.stderr.buffer.flush()
        while channel.recv_ready():
            sys.stdout.buffer.write(channel.recv(65536))
        while channel.recv_stderr_ready():
            sys.stderr.buffer.write(channel.recv_stderr(65536))
        return channel.recv_exit_status()
    finally:
        channel.close()
        client.close()


if __name__ == "__main__":
    raise SystemExit(main())
