# ubuntu-setup
Ubuntu 22.04 Automatic Setup and Permanent VNC

[Set a static IP address](#set-a-static-ip-address) · [Install OpenSSH Server](#install-openssh-server-on-ubuntu)

## Install OpenSSH Server on Ubuntu

> [!WARNING]
> Any device that can reach TCP port 22 can attempt to sign in, potentially including devices on the public Internet. SSH starts at boot. The installer adds a TCP/22 rule for all sources when UFW is installed. It leaves disabled UFW off. Authentication is required. Direct root login and empty passwords are disabled.

Use a fresh Ubuntu PC with systemd, Internet access, `wget`, `sudo`, and port 22 free. OpenSSH Server must be absent. Have a non-root account with a strong password or an authorized SSH key.

1. Open Terminal on the Ubuntu PC with **Ctrl + Alt + T**.
2. Copy the whole line below using the copy button at the top right of the code block.
3. Paste with **Ctrl + Shift + V**, press **Enter**, and enter your sudo password when prompted.

```bash
script=$(wget -qO- https://raw.githubusercontent.com/SooSun-code/ubuntu-setup/38ca66973b790af42e32bccf326126a4a83f013e/install-ssh.sh) && sudo bash -c "$script" -- --allow-any-source
```

[Review the exact installer this command downloads](https://github.com/SooSun-code/ubuntu-setup/blob/38ca66973b790af42e32bccf326126a4a83f013e/install-ssh.sh). This version has passed static checks only.

### Allow SSH through the firewall

Before starting SSH, the installer runs `ufw allow 22/tcp` if UFW is installed. With active UFW it checks the reported allow rule. With inactive UFW it displays saved rules and leaves the firewall off. If UFW is absent, it skips this step with a message. Earlier deny rules, other firewalls and router settings can still block access.

### Verify and enable the service

The installer runs `systemctl enable --now ssh.service`, checks that SSH is active and enabled at boot, displays its status, and checks for a local TCP/22 listener. To check again after reboot, run the following commands on the Ubuntu PC.

```bash
systemctl is-enabled ssh.service
systemctl is-active ssh.service
sudo ss -ltnp 'sport = :22'
```

Look for `enabled`, `active` and a `LISTEN` entry on port 22. Test a remote login separately.

### Connect from another computer

Use the Ubuntu username and a reachable IP address printed by the installer. Replace both placeholders below.

```bash
ssh YOUR_USERNAME@SERVER_IP
```


## Set a static IP address

Run this on the Ubuntu desktop with **Ethernet connected on `enp3s0`**. Changing the IP can disconnect remote sessions. The script requires NetworkManager, `wget`, Internet access and sudo privileges.

1. Press **Ctrl + Alt + T** on the Ubuntu PC.
2. Click the **Copy** icon at the top right of the command below. Paste into Terminal with **Ctrl + Shift + V** and press **Enter**.

```bash
script=$(wget -qO- https://raw.githubusercontent.com/SooSun-code/ubuntu-setup/093281bee9ce168dbc073a1df19ba453a0d745bd/set-ip.sh) && bash -c "$script"
```

3. Enter an **unused** address from `192.168.1.2` through `192.168.1.254`, or press **Enter** to use `192.168.1.223` if available. Enter your sudo password when prompted.
4. Check that you can reach the network. Type **yes** and press **Enter** within **60 seconds** to keep the change. Press **Enter** without typing or let the timer expire to restore the previous profile.

The script creates a new Ethernet profile with subnet mask `255.255.255.0` (/24), gateway `192.168.1.1` and DNS server `8.8.8.8`. Only use it on a network that matches these settings. After confirmation, save the restore command printed in Terminal in case you need to switch back later.

[Review the exact IP script](https://github.com/SooSun-code/ubuntu-setup/blob/093281bee9ce168dbc073a1df19ba453a0d745bd/set-ip.sh)
