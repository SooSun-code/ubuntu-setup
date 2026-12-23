# ubuntu-setup
Ubuntu 22.04 Automatic Setup and Permanent VNC

## Install OpenSSH Server on Ubuntu

> [!WARNING]
> Any device that can reach TCP port 22 can attempt to sign in, potentially including devices on the public Internet. SSH starts at boot. The installer allows port 22 from any source if UFW is active and leaves disabled UFW off. Authentication is required. Direct root login and empty passwords are disabled.

Use a fresh Ubuntu PC with systemd, Internet access, `wget`, `sudo`, and port 22 free. OpenSSH Server must be absent. Have a non-root account with a strong password or an authorized SSH key.

1. Open Terminal on the Ubuntu PC with **Ctrl + Alt + T**.
2. Copy the whole line below using the copy button at the top right of the code block.
3. Paste with **Ctrl + Shift + V**, press **Enter**, and enter your sudo password when prompted.

```bash
script=$(wget -qO- https://raw.githubusercontent.com/SooSun-code/ubuntu-setup/62cc4d9328f501f58a1089438fbd9c92ef39a8d9/install-ssh.sh) && sudo bash -c "$script" -- --allow-any-source
```

[Review the exact installer this command downloads](https://github.com/SooSun-code/ubuntu-setup/blob/62cc4d9328f501f58a1089438fbd9c92ef39a8d9/install-ssh.sh). This version has passed static checks only.

### Connect from another computer

Use the Ubuntu username and a reachable IP address printed by the installer. Replace both placeholders below.

```bash
ssh YOUR_USERNAME@SERVER_IP
```
