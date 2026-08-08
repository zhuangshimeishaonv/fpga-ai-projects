#!/usr/bin/env python3
import os

import paramiko

jump_host = os.environ.get("FPGA_JUMP_HOST", "192.168.1.143")
jump_user = os.environ.get("FPGA_JUMP_USER", "viva")
jump_key = os.environ.get("FPGA_JUMP_KEY")
board_host = os.environ.get("FPGA_BOARD_HOST", "192.168.1.3")
board_user = os.environ.get("FPGA_BOARD_USER", "root")
board_password = os.environ.get("FPGA_BOARD_PASSWORD")

if not jump_key:
    raise SystemExit("Set FPGA_JUMP_KEY to the SSH private-key path")
if not board_password:
    raise SystemExit("Set FPGA_BOARD_PASSWORD before running this script")

remote = paramiko.SSHClient()
remote.set_missing_host_key_policy(paramiko.AutoAddPolicy())
remote.connect(
    jump_host,
    username=jump_user,
    key_filename=jump_key,
    timeout=10,
)

transport = remote.get_transport()
channel = transport.open_channel(
    "direct-tcpip", (board_host, 22), ("127.0.0.1", 0)
)
board = paramiko.SSHClient()
board.set_missing_host_key_policy(paramiko.AutoAddPolicy())
board.connect(
    board_host,
    username=board_user,
    password=board_password,
    sock=channel,
    timeout=15,
    allow_agent=False,
    look_for_keys=False,
)

command = r"""
set -x
uname -a
cat /proc/cmdline
ls -l /dev/fb0 /dev/doomgpu /dev/input/event* 2>&1
ip addr show eth0
lsmod | grep doomgpu
cat /sys/class/graphics/fb0/name
cat /sys/class/graphics/fb0/virtual_size
cat /sys/class/graphics/fb0/bits_per_pixel
grep -E 'doomgpu|fb0|DoomGPU|usb|dwc' /var/log/messages 2>/dev/null | tail -60
dmesg | grep -E 'doomgpu|fb0|DoomGPU|usb|dwc' | tail -80
ps
chmod 700 /root/.ssh
chmod 600 /root/.ssh/authorized_keys
sync
"""
_, stdout, stderr = board.exec_command(command, timeout=30)
print(stdout.read().decode("utf-8", "replace"), end="")
print(stderr.read().decode("utf-8", "replace"), end="")
status = stdout.channel.recv_exit_status()
board.close()
remote.close()
raise SystemExit(status)
