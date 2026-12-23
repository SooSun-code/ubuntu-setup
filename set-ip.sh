#!/usr/bin/env bash
# Ubuntu Desktop / NetworkManager. Run at the local console.
set -euo pipefail
export LC_ALL=C
dev=enp3s0
if [[ -n ${SSH_CONNECTION:-}${SSH_TTY:-} ]]; then
  echo "Run from the Ubuntu desktop, outside SSH." >&2
  exit 1
fi
addr=${1:-}
if [[ -z $addr ]]; then
  read -rp "New IPv4 address [192.168.1.223]: " addr
  addr=${addr:-192.168.1.223}
fi
if [[ ! $addr =~ ^192\.168\.1\.([1-9][0-9]{0,2})$ ]] || (( BASH_REMATCH[1] < 2 || BASH_REMATCH[1] > 254 )); then
  echo "Use an unused address from 192.168.1.2 through 192.168.1.254." >&2
  exit 1
fi
old=$(nmcli -g GENERAL.CON-UUID device show "$dev")
[[ $old =~ ^[a-fA-F0-9-]{36}$ ]] || { echo "No active Ethernet profile on $dev."; exit 1; }
echo "$dev will switch to $addr/24, gateway 192.168.1.1, DNS 8.8.8.8."
echo "Make sure this address is available. Network connections may drop."
sudo -v
name="Static-$dev-$(date +%s)-$$"
sudo nmcli connection clone uuid "$old" "$name"
new=$(nmcli -g connection.uuid connection show id "$name")
rollback() {
  echo "Restoring previous profile..."
  sudo nmcli connection modify uuid "$new" connection.autoconnect no || true
  sudo nmcli -w 30 connection up uuid "$old" ifname "$dev" &&
    sudo nmcli connection delete uuid "$new" ||
    echo "Check Network Settings. Previous profile UUID is $old." >&2
}
trap rollback EXIT
trap 'exit 1' INT TERM HUP
sudo nmcli connection modify uuid "$new" connection.autoconnect no connection.interface-name "$dev" \
  ipv4.method manual ipv4.addresses "$addr/24" ipv4.gateway 192.168.1.1 \
  ipv4.dns 8.8.8.8 ipv4.ignore-auto-dns no ipv4.never-default no ipv4.may-fail no
sudo nmcli -w 30 connection up uuid "$new" ifname "$dev"
nmcli -g IP4.ADDRESS device show "$dev" | grep -Fx "$addr/24"
nmcli -f IP4.GATEWAY,IP4.DNS device show "$dev"
echo "Check connectivity now. Press Enter or wait 60 seconds to undo."
read -rt 60 -p "Type yes to keep this IP: " reply || exit 1
[[ $reply == yes ]] || exit 0
sudo nmcli connection modify uuid "$new" connection.autoconnect yes connection.autoconnect-priority 999
trap - EXIT INT TERM HUP
echo "Saved $addr on $dev. To restore the previous profile, run:"
echo "sudo nmcli connection up uuid $old ifname $dev && sudo nmcli connection delete uuid $new"
