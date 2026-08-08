#!/usr/bin/env python3
"""Run the wired-IP setup once with elevation through Task Scheduler."""

import base64
import os
import paramiko

HOST = "192.168.1.143"
USER = "viva"


def main() -> int:
    password = os.environ["DE1_REMOTE_PASSWORD"]
    client = paramiko.SSHClient()
    client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    client.connect(HOST, username=USER, password=password, timeout=20)
    ps = r'''
$ErrorActionPreference='Stop'
$name='DE1SocSetWiredIP'
Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
$action=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File C:\FPGA\de1soc_linux\remote_set_wired_ip.ps1 *> C:\FPGA\de1soc_linux\wired_ip.log'
$trigger=New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1))
Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -User 'DESKTOP-6JSAC70\viva' -Password '__PASSWORD__' -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName $name
Start-Sleep -Seconds 3
Get-ScheduledTaskInfo -TaskName $name | Select-Object LastTaskResult | Format-List
Get-NetIPAddress -InterfaceIndex 6 -AddressFamily IPv4 | Select-Object IPAddress,PrefixLength | Format-Table -AutoSize
'''.replace("__PASSWORD__", password.replace("'", "''"))
    encoded = base64.b64encode(ps.encode("utf-16le")).decode("ascii")
    _, stdout, stderr = client.exec_command(
        f"powershell -NoProfile -NonInteractive -EncodedCommand {encoded}", timeout=30
    )
    print(stdout.read().decode("utf-8", "replace"), end="")
    error = stderr.read().decode("utf-8", "replace")
    if error and "#< CLIXML" not in error:
        print(error, end="")
    client.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
