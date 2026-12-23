#!/usr/bin/env bash
# Install Ubuntu's OpenSSH server using the default SSH port.
set -euo pipefail
export LC_ALL=C
if (( EUID != 0 )); then
    echo "Run with sudo bash." >&2
    exit 1
fi
. /etc/os-release
if [[ $ID != ubuntu || ! -d /run/systemd/system ]]; then
    echo "This installer requires Ubuntu running systemd." >&2
    exit 1
fi

apt-get update
apt-get install -y openssh-server
systemctl enable --now ssh.service
/usr/sbin/sshd -t
systemctl is-active --quiet ssh.service || {
    echo "SSH failed to start. Check systemctl status ssh." >&2
    exit 1
}

if command -v ufw >/dev/null; then
    status=$(ufw status)
    if [[ $status == "Status: active"* ]]; then
        ufw allow 22/tcp
    else
        echo "UFW is inactive. No firewall rules changed."
    fi
fi

echo "SSH is active and enabled at boot."
login=${SUDO_USER:-root}
if [[ $login == root ]]; then login=YOUR_UBUNTU_USERNAME; fi
echo "From another computer, use the address on your network:"
for addr in $(hostname -I); do
    if [[ $addr == *.* && $addr != *:* ]]; then
        printf '  ssh %s@%s\n' "$login" "$addr"
    fi
done
echo "If no IPv4 address appears, check ip addr."
