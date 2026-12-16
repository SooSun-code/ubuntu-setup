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
    echo "GNOME RDP enabled, service and listener:"
    rdp_check || echo "RDP listener or service unavailable."
    sudo ss -ltnp '( sport = :5900 or sport = :8093 )'
    echo "Session: $XDG_SESSION_TYPE. Expect x11 and x11vnc on 5900 after reboot."
    echo "8093 needs the web application running separately."
}
# The GNOME Sharing master switch is UI state, not a persistent GSettings key.
# Use the named accessibility action only. Never toggle an already active switch.
enable_sharing_panel(){
    if ! /usr/bin/python3 -c 'import pyatspi' 2>/dev/null; then
        sudo apt-get update || return 1
        sudo apt-get install -y python3-pyatspi || return 1
    fi
    command -v gnome-control-center >/dev/null || return 1
    LANGUAGE=C gnome-control-center sharing >/dev/null 2>&1 &
    /usr/bin/python3 - <<'SHARING_PY'
import os, time, gettext, sys
import pyatspi as at

labels = {"Sharing", gettext.dgettext("gnome-control-center", "Sharing")}
roles = {at.ROLE_TOGGLE_BUTTON, at.ROLE_CHECK_BOX}
if hasattr(at, "ROLE_SWITCH"):
    roles.add(at.ROLE_SWITCH)

def candidates():
    for app in at.Registry.getDesktop(0):
        try:
            pid = app.get_process_id()
            if os.path.basename(os.readlink(f"/proc/{pid}/exe")) != "gnome-control-center":
                continue
            for window in app:
                if not window.getState().contains(at.STATE_ACTIVE):
                    continue
                todo = [window]
                while todo:
                    node = todo.pop()
                    if node.getRole() in roles and node.name in labels:
                        state = node.getState()
                        if state.contains(at.STATE_SHOWING) and state.contains(at.STATE_SENSITIVE):
                            yield node
                    todo.extend(child for child in node if child is not None)
        except (OSError, RuntimeError, AttributeError):
            continue

time.sleep(1)
for _ in range(20):
    switches = list(candidates())
    if len(switches) == 1:
        break
    time.sleep(0.4)
else:
    sys.exit("Could not identify a unique Sharing switch in the active Settings window.")
switch = switches[0]
if not switch.getState().contains(at.STATE_CHECKED):
    action = switch.queryAction()
    if action.nActions != 1 or not action.doAction(0):
        sys.exit("GNOME did not accept the Sharing switch action.")
for _ in range(15):
    time.sleep(0.2)
    if switch.getState().contains(at.STATE_CHECKED):
        print("Sharing switch verified ON in the open Settings panel.")
        print("GNOME may reset it when reopened if no built-in sharing service is active.")
        break
else:
    sys.exit("Could not verify that the Sharing switch turned on.")
SHARING_PY
}
# Ubuntu 22.04 GNOME 42 shares the logged-in desktop over RDP.
# Keep the GNOME VNC backend separate from the existing x11vnc server.
rdp_check(){
    gsettings get org.gnome.desktop.remote-desktop.rdp enable
    systemctl --user is-active gnome-remote-desktop.service
    ss -H -ltnp 'sport = :3389' | grep -F 'gnome-remote'
}
enable_remote_desktop(){
    local schema=org.gnome.desktop.remote-desktop.rdp dir cert key control
    dir="$HOME/.local/share/gnome-remote-desktop"
    cert=$(gsettings get "$schema" tls-cert | tr -d "'")
    key=$(gsettings get "$schema" tls-key | tr -d "'")
    if [[ -z $cert && -z $key ]]; then
        mkdir -p "$dir"
        dir=$(mktemp -d "$dir/ubuntu-setup-XXXXXXXX")
        key="$dir/rdp.key"
        cert="$dir/rdp.crt"
        openssl req -x509 -newkey rsa:3072 -nodes -days 825 -sha256 \
            -subj "/CN=$(hostname -s)" -keyout "$key" -out "$cert"
        chmod 600 "$key"
    fi
    [[ -r $key && -r $cert ]] || die "Existing RDP certificate or key missing. Check Settings > Sharing > Remote Desktop."
    openssl x509 -in "$cert" -noout -checkend 0 -fingerprint -sha256
    echo "RDP shares your logged-in GNOME session. Unlock the login keyring if prompted."
    read -rp "Allow RDP keyboard and mouse control? [y/N, default view only] " control
    # Match GNOME 42's libsecret schema without passing passwords on the command line.
    /usr/bin/python3 - "$me" <<'RDP_LOGIN'
import getpass, sys, gi
gi.require_version("Secret", "1")
from gi.repository import GLib, Secret
schema = Secret.Schema.new("org.gnome.RemoteDesktop.RdpCredentials",
                           Secret.SchemaFlags.NONE,
                           {"credentials": Secret.SchemaAttributeType.STRING})
if Secret.password_lookup_sync(schema, {}, None):
    print("Keeping existing GNOME RDP credentials.")
else:
    user = sys.argv[1]
    print("RDP username:", user)
    with open("/dev/tty", "w") as tty:
        pw = getpass.getpass("New unique RDP password (12+ characters): ", stream=tty)
        if len(pw) < 12 or pw != getpass.getpass("Confirm RDP password: ", stream=tty):
            sys.exit("Password too short or confirmation did not match.")
    data = GLib.Variant("a{sv}", {"username": GLib.Variant("s",user),
                                   "password": GLib.Variant("s",pw)}).print_(True)
    if not Secret.password_store_sync(schema, {}, Secret.COLLECTION_DEFAULT,
                                      "GNOME Remote Desktop RDP credentials", data, None):
        sys.exit("Could not store RDP credentials.")
RDP_LOGIN
    gsettings set "$schema" tls-key "$key"
    gsettings set "$schema" tls-cert "$cert"
    if [[ $control == [yY] ]]; then
        gsettings set "$schema" view-only false
    else
        gsettings set "$schema" view-only true
    fi
    gsettings set "$schema" enable true
    systemctl --user daemon-reload
    systemctl --user enable --now gnome-remote-desktop.service
    [[ $(gsettings get "$schema" enable) == true ]] || die "GNOME rejected the Remote Desktop setting."
    echo "GNOME Remote Desktop enabled. Checking the RDP listener..."
    for attempt in {1..10}; do
        if rdp_check >/dev/null; then
            echo "GNOME RDP is listening on TCP 3389."
            return 0
        fi
        sleep 1
    done
    echo "RDP listener unverified. Check after login with --check and unlock the keyring if needed." >&2
}
prepare_vnc_password(){
    local pw
    mkdir -p "$HOME/.vnc" "$HOME/.config/systemd/user"
    pw="$HOME/.vnc/local-desktop.passwd"
    if [[ ! -s $pw ]]; then
        echo "Choose a unique random 8-character VNC password and confirm saving."
        x11vnc -storepasswd "$pw"
        [[ -s $pw ]] || die "Password was not saved"
    fi
    chmod 600 "$pw"
}
configure_vnc(){
if gsettings list-keys org.gnome.desktop.remote-desktop.vnc 2>/dev/null | grep -Fx enable >/dev/null; then
    gsettings set org.gnome.desktop.remote-desktop.vnc enable false
fi
cat > "$HOME/.config/systemd/user/$unit" <<EOF
[Unit]
Description=Share the logged-in Xorg desktop
PartOf=graphical-session.target
After=graphical-session-pre.target


[Service]
ExecCondition=/usr/bin/test "\${XDG_SESSION_TYPE}" = x11
ExecStart=/usr/bin/x11vnc -rfbauth %h/.vnc/local-desktop.passwd -rfbport 5900 -forever -shared -nolookup
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
EOF
systemctl --user daemon-reload
systemctl --user enable "$unit"
sudo ufw allow 5900/tcp
}
enable_desktop_sharing(){
    enable_remote_desktop
    enable_sharing_panel || echo "Sharing switch not verified. Reopen Settings > Sharing to check it." >&2
}
vnc_all(){
    [[ ${XDG_SESSION_TYPE:-} == x11 ]] || die "Log into Ubuntu on Xorg first. x11vnc requires X11."
    echo "VNC TCP 5900 will accept all source IPs with the VNC password. Traffic is unencrypted."
    echo "Use a trusted isolated network. Do not expose 5900 to the Internet."
    echo "This restarts x11vnc, disconnects current viewers and enables GNOME RDP. Existing RDP firewall rules remain."
    echo "If UFW is inactive, RDP may also be reachable by anyone on your network."
    sudo ufw status verbose
    read -rp "Type APPLY to continue: " ok
    [[ $ok == APPLY ]] || exit 0
    sudo apt-get update
    sudo apt-get install -y x11vnc python3-pyatspi gnome-remote-desktop openssl gir1.2-secret-1
    prepare_vnc_password
    configure_vnc
    systemctl --user import-environment DISPLAY XDG_SESSION_TYPE
    if [[ -n ${XAUTHORITY:-} ]]; then systemctl --user import-environment XAUTHORITY; fi
    systemctl --user restart "$unit"
    enable_desktop_sharing
    sudo ufw status verbose
    if systemctl --user is-active --quiet "$unit" && ss -H -ltnp 'sport = :5900' | grep -F x11vnc; then
        echo "x11vnc is listening. Test from a second PC using the VNC password."
    else
        journalctl --user -u "$unit" -n 12 --no-pager || true
        die "Could not verify x11vnc on TCP 5900."
    fi
}
mode=full
case ${1:-} in
    --vnc-all) vnc_all </dev/tty; exit;;
    --remote-desktop-only) mode=rdp;;
    --sharing-only) enable_sharing_panel || die "Open Settings > Sharing and turn on the top switch manually."; exit;;
    --network-only) mode=network;;
    --no-sleep) disable_sleep; exit;;
    --check) check; exit;;
    '') ;;
    *) die "Usage: bash ubuntu-setup.sh [--check|--no-sleep|--network-only|--sharing-only|--remote-desktop-only|--vnc-all]";;
esac
exec </dev/tty
trap 'echo "Stopped at line $LINENO. Earlier changes may remain." >&2' ERR
stage_network(){
    local stamp backup
    stamp=$(date +%Y%m%d-%H%M%S)
    backup="before-static-$stamp"
    sudo nmcli connection clone uuid "$uuid" "$backup"
    sudo nmcli connection modify "$backup" connection.autoconnect no
    echo "Restore previous network with sudo nmcli connection up '$backup'"
    sudo nmcli connection modify uuid "$uuid" ipv4.method manual ipv4.addresses "$addr" \
        ipv4.gateway "$gw" ipv4.dns "$dns" connection.autoconnect yes
    echo "Saved settings for $dev. Reboot or reconnect locally to apply."
}
ip -br -4 addr
nmcli -f NAME,UUID,DEVICE connection show --active
viewer=
if [[ $mode == rdp ]]; then
    read -rp "Trusted Windows viewer PC private IPv4 (not this Ubuntu PC): " viewer
    [[ -n $viewer ]] || die "Viewer address required"
elif [[ $mode == full ]]; then
    [[ -f $conf ]] || die "GDM configuration missing"
    read -rp "New computer name (Enter keeps current): " name
    [[ -z $name || $name =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || die "Invalid hostname"
    read -rp "Trusted PC private IPv4 for RDP and 8093 only (VNC accepts all IPs): " viewer
    [[ -n $viewer ]] || die "Viewer address required"
fi
dev= local_ip= mask= gw= dns=
if [[ $mode != rdp ]]; then
    # Only consider active, NetworkManager-connected wired interfaces.
    devices=$(LC_ALL=C nmcli -t -f DEVICE,TYPE,STATE device status)
    mapfile -t wired < <(awk -F: '$2=="ethernet" && $3=="connected" {print $1}' <<< "$devices")
    case ${#wired[@]} in
        0) echo "No active managed Ethernet connection found. Check the cable and NetworkManager."
           if [[ $mode == network ]]; then exit 1; fi ;;
        1) dev=${wired[0]}
           echo "Automatically selected Ethernet device: $dev" ;;
        *) echo "Multiple active Ethernet devices:"
           for i in "${!wired[@]}"; do
               printf '%d) %s  ' "$((i+1))" "${wired[i]}"
               ip -o -4 addr show dev "${wired[i]}" | awk '{printf "%s ",$4} END {print ""}'
           done
           while true; do
               read -rp "Select device NUMBER (Enter keeps current networking): " choice
               [[ -n $choice ]] || break
               if [[ $choice =~ ^[1-9][0-9]{0,4}$ ]] && (( choice <= ${#wired[@]} )); then
                   dev=${wired[choice-1]}
                   break
               fi
               echo "Enter a listed number. The IP address comes next."
           done ;;
    esac
    if [[ -n $dev ]]; then
        read -rp "New local IPv4 for $dev (e.g. 192.168.1.223, Enter keeps current networking): " local_ip
        if [[ -z $local_ip ]]; then dev=; fi
    fi
    if [[ -n $dev ]]; then
        uuid=$(nmcli -t -f UUID,DEVICE connection show --active | awk -F: -v d="$dev" '$2 == d {print $1}')
        [[ $uuid =~ ^[a-fA-F0-9-]{36}$ ]] || die "No active profile"
        [[ $(LC_ALL=C nmcli -g ipv4.never-default connection show uuid "$uuid") != yes ]] || die "This profile forbids a default gateway. Select the primary Ethernet device."
        read -rp "Subnet mask or prefix (e.g. 255.255.255.0, 24 or /24): " mask
        read -rp "Default gateway IPv4 (e.g. 192.168.1.1): " gw
        read -rp "DNS server IPv4 (Enter uses gateway if it provides DNS): " dns
        dns=${dns:-$gw}
    elif [[ $mode == network ]]; then
        echo "Network unchanged."
        exit 0
    fi
fi
addr=$(python3 - "$viewer" "$dev" "$local_ip" "$mask" "$gw" "$dns" <<'PY'
import ipaddress as ip, sys
viewer,device,host,mask,gateway,dns=sys.argv[1:]
def parse(value,label):
    try:
        addr=ip.IPv4Address(value)
    except ValueError:
        sys.exit("Invalid IPv4 address for "+label)
    if addr.is_unspecified or addr.is_multicast or addr.is_reserved or addr.is_loopback:
        sys.exit("Use a unicast LAN address for "+label)
    return addr
v=None
if viewer:
    v=parse(viewer,"viewer")
    if not any(v in ip.ip_network(n) for n in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')):
        sys.exit("Use a private LAN viewer address.")
if device:
    h=parse(host,"local IP")
    g=parse(gateway,"gateway")
    parse(dns,"DNS")
    prefix=mask[1:] if mask.startswith("/") else mask
    try:
        net=ip.IPv4Network((h,prefix),strict=False)
    except ValueError:
        sys.exit("Invalid subnet. Use 255.255.255.0 or /24, for example.")
    if mask not in (str(net.netmask),str(net.prefixlen),"/"+str(net.prefixlen)):
        sys.exit("Enter a contiguous subnet mask or prefix.")
    if g not in net or h in (v,g) or any(x in (net.network_address,net.broadcast_address) for x in (h,g)):
        sys.exit("Use distinct usable local and gateway addresses in the same subnet. Local IP must differ from viewer IP.")
    print(f"{h}/{net.prefixlen}")
PY
)
if [[ -n $dev ]]; then
    echo "Device: $dev   Local IP: $addr   Subnet: $mask   Gateway: $gw   DNS: $dns"
    echo "Confirm the address is reserved for this PC. Changing IP can disconnect remote sessions."
fi
if [[ $mode == network ]]; then
    read -rp "Type APPLY to save Ethernet settings only: " ok
    [[ $ok == APPLY ]] || exit 0
    stage_network
    exit 0
fi
if [[ $mode == rdp ]]; then
    echo "Enable GNOME RDP and add a UFW rule for $viewer on TCP 3389. Existing rules remain."
    firewall=$(sudo env LC_ALL=C ufw status verbose)
    echo "$firewall"
    [[ $firewall == "Status: active"* ]] || die "UFW inactive. Configure an active firewall before enabling RDP for a single viewer."
    read -rp "Type APPLY to continue: " ok
    [[ $ok == APPLY ]] || exit 0
    sudo apt-get update
    sudo apt-get install -y gnome-remote-desktop openssl gir1.2-secret-1
    enable_remote_desktop
    sudo ufw allow from "$viewer" to any port 3389 proto tcp
    exit 0
fi
sudo -v
sudo apt-get update
sudo apt-get install -y x11vnc ufw systemd-timesyncd python3-pyatspi gnome-remote-desktop openssl gir1.2-secret-1
sudo ufw status verbose
sudo ss -ltnp
echo "Will auto-login $me, disable idle locking and system-wide sleep (AC and battery), switch to Xorg,"
echo "disable GNOME VNC if present, and enable UFW. Existing firewall rules remain."
echo "Other inbound services including SSH may be blocked. Use a physically secure PC."
echo "GNOME RDP will also be enabled on TCP 3389 for the trusted viewer."
echo "VNC TCP 5900 accepts all source IPs with a password. Traffic is unencrypted. Use an isolated LAN."
echo "Hostname: ${name:-unchanged}. Static IP: ${addr:-unchanged}"
read -rp "Also allow SSH TCP 22 from this viewer? [y/N] " ssh
read -rp "Type APPLY to continue: " ok
[[ $ok == APPLY ]] || exit 0
prepare_vnc_password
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
configure_vnc
sudo ufw allow from "$viewer" to any port 8093 proto tcp
if [[ $ssh == [yY] ]]; then sudo ufw allow from "$viewer" to any port 22 proto tcp; fi
sudo ufw --force enable
if [[ -n $dev ]]; then stage_network; fi
enable_desktop_sharing
sudo ufw allow from "$viewer" to any port 3389 proto tcp
echo "Settings staged. Reboot to apply, then run bash ubuntu-setup.sh --check."
read -rp "Reboot now? [y/N] " answer
if [[ $answer == [yY] ]]; then sudo systemctl reboot; fi
