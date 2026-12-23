#!/usr/bin/env bash
# Console-only Ubuntu test. Usage: sudo bash install-ssh.sh CLIENT_IPV4
# No boot listener. Persistent masks protect package installation and reboot.
# The independent nftables guard stays until reboot, even on failure.
set -euo pipefail
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
die() { echo "Stopped: $*" >&2; exit 1; }

(( EUID == 0 )) || die "Run with sudo from the local console."
. /etc/os-release
[[ $ID == ubuntu && -d /run/systemd/system ]] || die "Requires Ubuntu with systemd."
[[ -z ${SSH_CONNECTION:-} ]] || die "Use the local console."
command -v ufw >/dev/null || die "UFW is required."
status=$(ufw status verbose) || die "Cannot inspect UFW."
[[ $status == 'Status: active'$'\n'* ]] || die "UFW is inactive. No changes made."
(( $# == 1 )) || die "Supply exactly one trusted client IPv4 address."
client=$1
python3 - "$client" <<'PY' || die "Expected one unicast IPv4 address, without a subnet."
import ipaddress, sys
a = ipaddress.IPv4Address(sys.argv[1])
if str(a) != sys.argv[1] or a.is_loopback or a.is_multicast or a.is_reserved or int(a) < 2**24:
    sys.exit(1)
PY

check_ufw() {
    local report
    report=$(ufw status verbose) || die "Cannot read UFW."
    # Intentionally refuse extra rules, comments and unfamiliar formats.
    awk -v ip="$client" '
        NR == 1 && $0 == "Status: active" { active=1; next }
        /^Default: deny \(incoming\),/ { deny=1; next }
        /^Logging: / || /^New profiles: / || !NF { next }
        $1=="To" && $2=="Action" && $3=="From" && NF==3 { next }
        $1=="--" && $2=="------" && $3=="----" && NF==3 { next }
        $1=="22/tcp" && $2=="ALLOW" && $3=="IN" && $4==ip && NF==4 { rules++; next }
        { bad=1 }
        END { exit !(active && deny && rules==1 && !bad) }
    ' <<< "$report" || die "Require active UFW, default deny incoming and only 22/tcp ALLOW IN from $client."
}
check_ufw
for cmd in nft ss timeout systemctl apt-get dpkg-query; do
    command -v "$cmd" >/dev/null || die "Missing prerequisite: $cmd"
done
no_listener() {
    local sockets
    sockets=$(ss -H -ltn 'sport = :22') || die "Cannot check TCP port 22."
    [[ -z $sockets ]] || die "TCP port 22 is already in use."
}
no_listener
packages=$(dpkg-query -W -f='${Package} ${db:Status-Status}\n') || die "Cannot inspect packages."
if grep -q '^openssh-server ' <<< "$packages"; then
    die "Fresh installation only. Found an existing OpenSSH server package record."
fi
[[ ! -e /etc/ssh/sshd_config && ! -e /usr/sbin/sshd ]] || die "Existing SSH server files."
for unit in ssh.socket ssh.service; do
    state=$(systemctl show -p LoadState --value "$unit") || die "Cannot inspect $unit."
    [[ $state == not-found ]] || die "Existing unit: $unit ($state)."
done

# A separate base chain drops disallowed traffic even if other UFW rules
# or custom before.rules would accept it. Create atomically, never reuse.
nft -f - <<EOF
create table inet ssh_install_guard
add chain inet ssh_install_guard inbound { type filter hook input priority -10; policy accept; }
add rule inet ssh_install_guard inbound meta nfproto ipv6 tcp dport 22 drop
add rule inet ssh_install_guard inbound ip saddr != $client tcp dport 22 drop
EOF
guard=$(nft -n list table inet ssh_install_guard)
[[ -n $guard && $guard == *"hook input"* && $guard == *"$client"* && $guard == *"drop"* ]] || die "Cannot confirm guard."
echo "Guard installed until reboot. SSH service and socket will remain masked."
systemctl mask ssh.socket ssh.service
systemctl daemon-reload
verify() {
    local current unit state
    current=$(nft -n list table inet ssh_install_guard) || die "Guard missing."
    [[ $current == "$guard" ]] || die "Guard changed."
    check_ufw
    for unit in ssh.socket ssh.service; do
        state=$(systemctl show -p LoadState --value "$unit") || die "Cannot verify $unit."
        [[ $state == masked ]] || die "$unit is not masked."
    done
    no_listener
}
verify
apt-get update
verify
apt-get install -y openssh-server
systemctl daemon-reload
verify

# Use the distribution config but reject extra listening addresses/ports.
install -d -m 0755 -o root -g root /run/sshd
args=(-4 -p 22 -o PermitRootLogin=no -o DisableForwarding=yes)
/usr/sbin/sshd -t "${args[@]}"
config=$(/usr/sbin/sshd -T "${args[@]}")
[[ $(grep '^listenaddress ' <<< "$config") == 'listenaddress 0.0.0.0:22' ]] || die "Unexpected listener configuration."
verify
echo "Starting a foreground SSH test for $client only. Stop with Ctrl+C or wait 15 minutes."
exec timeout 15m /usr/sbin/sshd -D -e "${args[@]}"
