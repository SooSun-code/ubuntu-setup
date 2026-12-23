#!/usr/bin/env bash
# Usage from a local console: sudo bash install-ssh.sh --allow-any-source
#
# WARNING: Persistent SSH on TCP/22 on all available interfaces. Any host
# with a route to this PC, potentially including the public Internet over
# IPv4 or IPv6, can attempt login. No client IP allowlist or time limit.
# Use a non-root account with a strong password or an authorized SSH key.
# Ubuntu's authentication policy still applies. Password login is not forced.
#
# Requires a fresh Ubuntu system with systemd, sudo/root, apt repository
# access, iproute2 (ss), a free port 22 and no previous server or unit masks.
# Do not use to migrate the restricted test install or a customized server.
# If UFW is installed, add a persistent any-source TCP/22 allow rule. Inactive
# UFW stays off. Existing earlier denies, other firewalls, NAT, cloud rules
# and routing can still block connections. No router settings are changed.
# On failure inspect SSH units, configuration and UFW before retrying.
# Package changes, protective masks or firewall rules may remain.
set -euo pipefail
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
die() { echo "Stopped: $*" >&2; exit 1; }

[[ $# == 1 && $1 == --allow-any-source ]] ||
    die "To expose persistent SSH to all reachable sources, pass --allow-any-source."
(( EUID == 0 )) || die "Run with sudo from the local console."
. /etc/os-release
[[ $ID == ubuntu && -d /run/systemd/system ]] || die "Ubuntu with systemd required."
echo "WARNING: All reachable IPv4 and IPv6 clients may attempt SSH login on TCP/22, including after reboot."

for cmd in ss systemctl apt-get dpkg-query; do
    command -v "$cmd" >/dev/null || die "Missing prerequisite: $cmd"
done
free_port() {
    local listeners
    listeners=$(ss -H -ltn 'sport = :22') || die "Cannot inspect TCP/22."
    [[ -z $listeners ]] || die "Port 22 already has a listener."
}
free_port
packages=$(dpkg-query -W -f='${Package}\n')
if grep -Fxq openssh-server <<< "$packages"; then
    die "Existing openssh-server package record. Use a fresh install."
fi
[[ ! -e /usr/sbin/sshd && ! -e /etc/ssh/sshd_config ]] || die "Existing SSH server files."
policy=/etc/ssh/sshd_config.d/00-ubuntu-setup.conf
[[ ! -e $policy && ! -L $policy ]] || die "Existing $policy."
for unit in ssh.socket ssh.service; do
    state=$(systemctl show -p LoadState --value "$unit") || [[ $state == not-found ]] || die "Cannot inspect $unit."
    [[ $state == not-found ]] || die "Existing $unit ($state)."
done

# Install only while both activation paths are blocked. Keep the masks
# across reboot if interrupted before the configuration passes validation.
check_masks() {
    local unit state
    for unit in ssh.socket ssh.service; do
        state=$(systemctl show -p LoadState --value "$unit")
        [[ $state == masked ]] || die "Cannot verify mask for $unit."
    done
    free_port
}
echo "[1/3] Install OpenSSH Server and check its configuration"
apt-get update
systemctl mask ssh.socket ssh.service
systemctl daemon-reload
check_masks
apt-get install -y openssh-server
systemctl daemon-reload
check_masks

install -d -m 0755 -o root -g root /run/sshd /etc/ssh/sshd_config.d
( set -C; printf '%s\n' 'PermitEmptyPasswords no' 'PermitRootLogin no' > "$policy" )
/usr/sbin/sshd -t
config=$(/usr/sbin/sshd -T)
for setting in 'permitemptypasswords no' 'permitrootlogin no' 'addressfamily any' 'port 22'; do
    grep -Fxq "$setting" <<< "$config" || die "Expected SSH setting: $setting"
done

echo "[2/3] Allow SSH through the firewall"
if command -v ufw >/dev/null; then
    # Save the rule even on a fresh PC where UFW is disabled.
    # Do not enable UFW or change the priority of existing firewall rules.
    ufw allow 22/tcp || die "Could not add the UFW rule for TCP/22."
    status=$(ufw status verbose) || die "Cannot read UFW status."
    case "$status" in
        'Status: active'*)
            printf '%s\n' "$status"
            grep -Eq '^22/tcp[[:space:]]+ALLOW[[:space:]]+IN[[:space:]]+Anywhere([[:space:]]|$)' <<< "$status" ||
                die "Could not confirm an active UFW allow rule for TCP/22."
            echo "UFW reports an allow rule for TCP/22. Earlier deny rules may still apply."
            ;;
        'Status: inactive')
            echo "UFW is inactive. TCP/22 rule saved for future use. UFW remains off."
            ufw show added
            ;;
        *) die "Cannot determine UFW state." ;;
    esac
else
    echo "UFW not installed. No firewall changes made. Check any other firewall for TCP/22."
fi

echo "[3/3] Verify and enable the SSH service"
check_masks
systemctl unmask ssh.socket ssh.service
systemctl daemon-reload
systemctl enable --now ssh.service || die "Cannot enable or start SSH. Check journalctl -u ssh.service."
systemctl is-enabled --quiet ssh.service || die "SSH is not enabled at boot."
systemctl is-active --quiet ssh.service || die "SSH is not active."
systemctl --no-pager --lines=0 status ssh.service
listeners=$(ss -H -ltn 'sport = :22')
[[ -n $listeners ]] || die "No TCP/22 listener. Inspect ssh.service and ssh.socket."
echo "Verified locally: SSH is active, enabled at boot and listening on TCP/22."
printf '%s\n' "$listeners"
echo "Test from another computer: ssh YOUR_USERNAME@SERVER_IP"
hostname -I
