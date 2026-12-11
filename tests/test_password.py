#!/usr/bin/env python3
"""Integration test for an isolated, disposable Ubuntu runner only."""
import os
import pathlib
import subprocess
import pexpect

assert os.geteuid() == 0
name = "oracletest"
password = "test-only-8297-Dock!"
home = pathlib.Path("/home") / name
subprocess.run(["useradd", "-m", "-s", "/bin/bash", name], check=True)
key = "/tmp/oracle-test-key"
subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key], check=True)
sshdir = home / ".ssh"
sshdir.mkdir(mode=0o700)
(sshdir / "authorized_keys").write_bytes(pathlib.Path(key + ".pub").read_bytes())
subprocess.run(["chown", "-R", name + ":" + name, str(sshdir)], check=True)
os.chmod(sshdir / "authorized_keys", 0o600)
os.makedirs("/run/sshd", exist_ok=True)
child = pexpect.spawn("/bin/bash", ["tests/draft-oracle-setup.sh"], encoding="utf-8", timeout=30)
child.logfile = None
child.expect("选择：")
child.sendline("3")
child.expect("要允许密码登录的普通用户名：")
child.sendline(name)
child.expect("New password:")
child.sendline(password)
child.expect("Retype new password:")
child.sendline(password)
child.expect("已允许 SSH 密码认证")
child.expect("选择：")
child.sendline("0")
child.expect(pexpect.EOF)
child.close()
assert child.exitstatus == 0, (child.exitstatus, child.signalstatus, child.before)
subprocess.run(["systemctl", "start", "ssh.service"], check=True)
config = subprocess.check_output(["sshd", "-T"], text=True).splitlines()
port = next(line.split()[1] for line in config if line.startswith("port "))
common = ["-p", port, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=5"]
target = name + "@127.0.0.1"
subprocess.run(["sshpass", "-p", password, "ssh", *common, "-o", "PreferredAuthentications=password", "-o", "PubkeyAuthentication=no", target, "true"], check=True)
subprocess.run(["ssh", *common, "-i", key, "-o", "BatchMode=yes", target, "true"], check=True)
print("Password and key login both succeeded.")

