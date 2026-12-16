#!/usr/bin/env bash
# Ubuntu 22.04 Desktop. Run as the intended local GNOME user.
set -Eeuo pipefail
umask 077
die(){ echo "$*" >&2; exit 1; }
[[ $EUID != 0 && -z ${SSH_CONNECTION:-} && -n ${DISPLAY:-} && ${XDG_CURRENT_DESKTOP:-} == *GNOME* ]] || die "Run in local GNOME Terminal without sudo."
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 22.04 ]] || die "Ubuntu 22.04 only"
me=$(id -un)
conf=/etc/gdm3/custom.conf
unit=local-desktop-vnc.service
sleep_file=/etc/systemd/sleep.conf.d/99-ubuntu-setup-awake.conf
sleep_policy(){
    printf '%s\n' '[Sleep]' AllowSuspend=no AllowHibernation=no AllowHybridSleep=no AllowSuspendThenHibernate=no
}
check_sleep(){
    if sleep_policy | sudo cmp -s - "$sleep_file"; then
        echo "No-sleep configuration verified in $sleep_file"
    else
        echo "No-sleep configuration missing or different in $sleep_file" >&2
        return 1
    fi
}
check_display(){
    echo "GNOME blank-screen delay (expect uint32 0):"
    gsettings get org.gnome.desktop.session idle-delay
    echo "GNOME idle dimming (expect false):"
    gsettings get org.gnome.settings-daemon.plugins.power idle-dim
    if [[ ${XDG_SESSION_TYPE:-} == x11 ]] && command -v xset >/dev/null; then
        LC_ALL=C xset q | grep -E 'timeout:|DPMS is|DPMS Extension' || true
    fi
}
keep_display_on(){
    # Persistent settings for the logged-in GNOME user.
    gsettings set org.gnome.desktop.session idle-delay 0
    gsettings set org.gnome.settings-daemon.plugins.power idle-dim false
    # Also clear independent Xorg timers for the current session.
    if [[ ${XDG_SESSION_TYPE:-} == x11 ]] && command -v xset >/dev/null; then
        xset s off || echo "Could not disable Xorg screen saver" >&2
        xset -dpms || echo "Xorg display power control unavailable" >&2
    fi
    check_display
}
disable_sleep(){
    echo "Disabling GNOME idle blanking, dimming, system-wide sleep and hibernation, including manual sleep and battery use."
    sudo -v
    sudo mkdir -p /etc/systemd/sleep.conf.d
    sleep_policy | sudo tee "$sleep_file" >/dev/null
    sudo chmod 0644 "$sleep_file"
    check_sleep
    keep_display_on
}
check(){
    hostnamectl
    ip -br address
    timedatectl status
    check_sleep || true
    check_display
    sudo ufw status verbose
    systemctl --user status "$unit" --no-pager || true
    sudo ss -ltnp '( sport = :5900 or sport = :8093 )'
    echo "Session: $XDG_SESSION_TYPE. Expect x11 and x11vnc on 5900 after reboot."
    echo "8093 needs the web application running separately."
}
case ${1:-} in
    --no-sleep) disable_sleep; exit;;
    --check) check; exit;;
    '') ;;
    *) die "Usage: bash ubuntu-setup.sh [--check|--no-sleep]";;
esac
exec </dev/tty
trap 'echo "Stopped at line $LINENO. Earlier changes may remain." >&2' ERR
[[ -f $conf ]] || die "GDM configuration missing"
ip -br -4 addr
nmcli -f NAME,UUID,DEVICE connection show --active
read -rp "New computer name (Enter keeps current): " name
[[ -z $name || $name =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || die "Invalid hostname"
read -rp "One trusted viewer PC private IPv4 address (also gets 8093 access): " viewer
read -rp "Ethernet device for static IPv4 (Enter keeps current networking): " dev
addr= gw= dns=
if [[ -n $dev ]]; then
    [[ $dev =~ ^[a-zA-Z0-9_.-]+$ && $(nmcli -g GENERAL.TYPE device show "$dev") == ethernet ]] || die "Select active Ethernet"
    uuid=$(nmcli -g GENERAL.CON-UUID device show "$dev")
    [[ $uuid =~ ^[a-fA-F0-9-]{36}$ ]] || die "No active profile"
    read -rp "Unused host IPv4 with prefix (e.g. 192.168.1.50/24): " addr
    read -rp "Gateway IPv4: " gw
    read -rp "DNS IPv4: " dns
fi
python3 - "$viewer" "$addr" "$gw" "$dns" <<'PY'
import ipaddress as ip, sys
v,a,g,d=sys.argv[1:]
v=ip.IPv4Address(v)
if not any(v in ip.ip_network(n) for n in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')):
    sys.exit("Use a private LAN viewer address.")
if a:
    h=ip.IPv4Interface(a)
    net=h.network
    gateway=ip.IPv4Address(g)
    ip.IPv4Address(d)
    if gateway not in net or h.ip in (v,gateway) or any(x in (net.network_address,net.broadcast_address) for x in (gateway,h.ip)):
        sys.exit("Invalid host or gateway.")
PY
sudo -v
sudo apt-get update
sudo apt-get install -y x11vnc ufw systemd-timesyncd
sudo ufw status verbose
sudo ss -ltnp
echo "Will auto-login $me, disable idle locking and system-wide sleep (AC and battery), switch to Xorg,"
echo "disable GNOME VNC if present, and enable UFW. Existing firewall rules remain."
echo "Other inbound services including SSH may be blocked. Use a physically secure PC."
echo "VNC is unencrypted. Use an isolated trusted network. Viewer: $viewer"
echo "Hostname: ${name:-unchanged}. Static IP: ${addr:-unchanged} $gw $dns"
read -rp "Also allow SSH TCP 22 from this viewer? [y/N] " ssh
read -rp "Type APPLY to continue: " ok
[[ $ok == APPLY ]] || exit 0
mkdir -p "$HOME/.vnc" "$HOME/.config/systemd/user"
pw="$HOME/.vnc/local-desktop.passwd"
if [[ ! -s $pw ]]; then
    echo "Choose a unique random 8-character VNC password and confirm saving."
    x11vnc -storepasswd "$pw"
    [[ -s $pw ]] || die "Password was not saved"
fi
chmod 600 "$pw"
stamp=$(date +%Y%m%d-%H%M%S)
sudo cp -a "$conf" "$conf.$stamp"
sudo cp -a /etc/hosts "/etc/hosts.$stamp"
echo "Backup suffix .$stamp"
sudo python3 - "$conf" "$me" "$name" "$(hostname)" <<'PY'
import sys,re,pathlib,configparser
f,user,name,old=sys.argv[1:]
c=configparser.RawConfigParser(strict=False)
c.optionxform=str
c.read(f)
if not c.has_section('daemon'): sys.exit("Missing GDM daemon section")
c['daemon'].update(dict(WaylandEnable='false',AutomaticLoginEnable='true',AutomaticLogin=user,TimedLoginEnable='false'))
with open(f,'w') as out: c.write(out,space_around_delimiters=False)
if name and name!=old:
    p=pathlib.Path('/etc/hosts')
    lines=p.read_text().splitlines()
    for i,line in enumerate(lines):
        if line.split()[:1]==['127.0.1.1']:
            lines[i]='127.0.1.1\t'+name+' '+' '.join(x for x in line.split()[1:] if x not in (old,name))
            break
    else: lines.append('127.0.1.1\t'+name)
    p.write_text('\n'.join(lines)+'\n')
PY
if [[ -n $name ]]; then sudo hostnamectl set-hostname "$name"; fi
sudo timedatectl set-timezone Asia/Singapore
sudo timedatectl set-ntp true
sudo systemctl restart systemd-timesyncd
sudo loginctl enable-linger "$me"
gsettings set org.gnome.desktop.screensaver lock-enabled false
gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type nothing
disable_sleep
if gsettings list-keys org.gnome.desktop.remote-desktop.vnc 2>/dev/null | grep -Fx enable >/dev/null; then
    gsettings set org.gnome.desktop.remote-desktop.vnc enable false
fi
for port in 5900 8093; do sudo ufw allow from "$viewer" to any port "$port" proto tcp; done
if [[ $ssh == [yY] ]]; then sudo ufw allow from "$viewer" to any port 22 proto tcp; fi
sudo ufw --force enable
cat > "$HOME/.config/systemd/user/$unit" <<EOF
[Unit]
Description=Share the logged-in Xorg desktop
PartOf=graphical-session.target
After=graphical-session-pre.target


[Service]
ExecCondition=/usr/bin/test "\${XDG_SESSION_TYPE}" = x11
ExecStart=/usr/bin/x11vnc -rfbauth %h/.vnc/local-desktop.passwd -rfbport 5900 -allow $viewer -forever -shared -nolookup
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
EOF
systemctl --user daemon-reload
systemctl --user enable "$unit"
if [[ -n $dev ]]; then
    backup="before-static-$stamp"
    sudo nmcli connection clone uuid "$uuid" "$backup"
    sudo nmcli connection modify "$backup" connection.autoconnect no
    echo "Restore previous network with sudo nmcli connection up '$backup'"
    sudo nmcli connection modify uuid "$uuid" ipv4.method manual ipv4.addresses "$addr" ipv4.gateway "$gw" ipv4.dns "$dns" connection.autoconnect yes
fi
echo "Settings staged. Reboot to apply, then run bash ubuntu-setup.sh --check."
read -rp "Reboot now? [y/N] " answer
if [[ $answer == [yY] ]]; then sudo systemctl reboot; fi
