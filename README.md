# BBT OS

**Bug Bounty Toolkit Edition** - an installable overlay that turns Kali Linux
into a focused bug bounty workstation for **Web**, **Wireless**, **Android**
and **Windows / Active Directory** hunting.

BBT OS is not a Kali ISO fork. It is a reproducible overlay: clone the repo,
run one installer, and a stock Kali Rolling system gets the tools, launcher,
wallpaper and identity of BBT OS. `ID=kali` is preserved in `os-release`, so
Kali tooling, repositories and updates keep working normally.

> **Authorized testing only.** Use every tool here only against systems you
> own or have written permission to test, and stay inside the published
> program scope. BBT refuses to scan without an explicit authorization flag
> and a matching scope file.

## Developer

- **AmirHossein Zarei** (امیرحسین زارعی) - `A-z-exe`
- GitHub: [github.com/A-z-exe](https://github.com/A-z-exe)
- Project page: [github.com/A-z-exe/bbt-os](https://github.com/A-z-exe/bbt-os)
- Email: 207771865+A-z-exe@users.noreply.github.com
- Upstream: [Kali Linux](https://www.kali.org/) by OffSec (not affiliated)

## What you get

| Area | Contents |
| --- | --- |
| **Web / Recon** | subfinder, httpx, katana, nuclei, ffuf, wfuzz, whatweb, wafw00f, gobuster, feroxbuster, dirb, dirsearch, nikto, sqlmap, commix, dalfox, WPScan, amass, dnsx, naabu, dnsrecon, fierce, recon-ng, sslscan, testssl.sh, gowitness, theHarvester, arjun, exploitdb, nmap, masscan, hydra |
| **Exploitation / proxy** | Metasploit Framework (`msfconsole`), Burp Suite, Wireshark (`tshark`), John the Ripper |
| **Wireless** | `bbt-wifi` engine: adapter/monitor check, scan cache, automatic method choice, PMKID/SAE (hcxdumptool), 4-way handshake (aircrack-ng), WPS Pixie Dust (reaver/bully), WEP, hashcat/john cracking, run history, cleanup |
| **Android** | adb, fastboot, apktool, jadx + JADX GUI, apksigner, dex2jar, jd-gui, scrcpy, frida-tools, objection, MobSF (Docker), `bbt-android-recovery` for device state, data copy and owned-device lock removal |
| **Windows / AD** | Impacket, NetExec, Evil-WinRM, Responder, Enum4linux-ng, BloodHound.py |
| **Smart card / NFC** | PC/SC readers (`pcsc_scan`, OpenSC), ATR and PKCS#15/PIV certificates, NFC tag scan, NDEF read/write and MIFARE dump (authorized cards only) |
| **Workflows** | `bbt-auto`: autonomous chain that detects the target kind (web, internal network/AD, IoT/smart home, local system, APK) and runs recon → vulnerability scan → safe PoC verification → unified report; `bbt-workflow`: matched chains `web`, `wordpress`, `android`, `ad`, every host checked against the scope file; `bbt-surface`: scope-gated header, discovery and JavaScript bundle audit with a report draft; `bbt-audit`: passive web security audit (TLS, headers, cookies, redirects, sensitive paths); `bbt-credtest`: scope-gated login-form password test wrapped around hydra with Tor/proxy routing; `bbt-autohunt`: one-command automated recon → scan → PoC hints → Markdown report |
| **Bounty / income** | `bbt-bounty`: program workspaces, path-aware scope, report quality gate (PoC, evidence, impact, excluded classes), CVSS v3.1 scoring, submission ledger and per-program earnings |
| **Kernel / drivers** | headers, DKMS build tools, Wi-Fi/NFC firmware, `cfg80211`/`mac80211`/`nfc` modules, regdb, `rfkill`, open-vm-tools, `bbt-ktune` for reversible scan tuning |
| **Toolkit** | [BBT Toolkit](https://github.com/A-z-exe/BugBountyToolkit) with scope-gated `-m auto` orchestration |
| **Desktop** | searchable neon GTK launcher with a designed 43-icon set, live status footer, BBT wallpaper, menu entry, double-click installers |
| **Health** | `bbt-os-doctor` audits kernel, services, adapters, toolchain, data and integrations, with `--fix` |
| **Performance** | `bbt-os-tune` auto-detects the device (VM, low RAM, laptop, software rendering) and optimizes sysctl, CPU governor, disk I/O scheduler, THP and XFCE compositing; runs automatically on install/refresh |
| **Access** | `bbt-access`: authenticated web terminal with a public https link (Serveo, localhost.run, Cloudflare), LAN mode, auto-expiry, plus `SmartCardRdp.exe` and `SmartCardRelay.exe` helpers for Windows 7/10/11 |

Additional desktop work:

- Hostname `bbt-os`, `os-release` pretty name and MOTD/issue branding.
- BBT OS boot splash (Plymouth) and boot-menu artwork (GRUB) replace the Kali
  dragon at boot, with a neon progress bar and password prompt.
- Branded login and lock screen (LightDM greeter artwork, BBT lock dialog,
  avatar) with `Ctrl+Alt+L` locking the session.
- The BBT OS launcher opens automatically a few seconds after login.
- Sleep, suspend, hibernate, screen blanking and lock disabled for long scans.
- VMware cursor fix (Adwaita cursor, `xsetroot` at login and `SWcursor` Xorg
  fallback for guests where `vmwgfx` loses the hardware cursor plane).
- Desktop performance on VMs / software rendering: XFCE's compositor is
  disabled when llvmpipe or `vmwgfx` is detected, and duplicate legacy
  launcher/no-blank autostart entries from older installs are cleaned up.
- Double-click installation for `.deb`, `.rpm`, `.AppImage`, `.run`, `.sh` and
  executable files, entirely through GUI dialogs (no terminal window), with an
  explicit confirmation before anything is installed or run.

## Bug disclosure & report resources

For tracking fresh web bugs and reading real disclosed reports, these sources are useful:

- **HackerOne Disclosed Reports** — archive of disclosed reports; search by severity, weakness type and program.
- **HackerOne Hacktivity** — public reports on HackerOne itself.
- **Bugcrowd Disclosures** — public disclosures from Bugcrowd programs.
- **NVD** — CVE-registered vulnerabilities; useful for checking vulnerable versions and patches.
- **BugBountyHunter: Disclosed Reports** — public reports grouped by bug type.
- **HuntDeck disclosed reports** — review the archive sorted by date for the newest cases.

Use disclosures for learning and testing in authorized environments only. A public report does not imply permission to test the same target.

## Install
sets and MobSF image.

```bash
git clone https://github.com/A-z-exe/bbt-os.git
cd bbt-os
sudo bash install.sh
```

The installer is idempotent and logs to `/var/log/bbt-os-provision.log`.
Log out and back in (or reboot) once so hostname, wallpaper and cursor changes
reach the graphical session.

### Install on Android (Termux)

BBT OS runs on an Android phone or tablet inside **Termux** — no root, no custom
recovery. It installs a Kali userland under `proot-distro` and applies the BBT OS
overlay headlessly (web + Android-analysis + toolkit + workflows + audit).

```bash
pkg install -y git
git clone https://github.com/A-z-exe/bbt-os.git
bash bbt-os/install-termux.sh
```

Then use `bbt --help` (toolkit) or `bbt-shell` (root shell in the Kali userland).
The Kali rootfs is cached under `$PREFIX/var/lib/proot-distro/installed-rootfs/kali`;
re-running the installer updates it (apt layers are idempotent). Any `--no-*` /
`--web-only` option from below is passed straight through, e.g.
`bash bbt-os/install-termux.sh --web-only`.

### Install options

```text
--headless         no desktop/systemd/hardware (containers, chroot, Termux)
--no-upgrade       skip apt full-upgrade
--no-web           skip web/recon tools and database refresh
--no-android       skip Android tools
--no-windows       skip Windows/AD tools
--no-mobsf         skip Docker and MobSF
--no-bbt           skip the BBT Toolkit checkout
--no-desktop       skip launcher, wallpaper and file associations
--no-branding      skip hostname, os-release, issue and MOTD
--no-boot          skip the BBT OS boot splash and GRUB artwork
--no-lock          skip lock/login screen branding and lock settings
--no-smartcard     skip smart card / NFC tools
--no-kernel        skip kernel headers, firmware and module setup
--no-wifi          skip wireless tools and the bbt-wifi engine
--no-workflows     skip the matched workflow engine
--no-audit         skip installing the health doctor
--web-only         web tooling only
--target-user USER choose the desktop user (default: SUDO_USER)
```

Examples:

```bash
sudo bash install.sh --no-upgrade              # keep the current Kali snapshot
sudo bash install.sh --web-only                # smallest useful install
sudo bash install.sh --no-mobsf --no-windows   # skip the large Docker image
```

Environment variables:

- `BBT_MOBSF_PULL=0` - install Docker but do not pull the MobSF image.
- `BBT_TARGET_USER=alice` - same as `--target-user alice`.
- `BBT_OS_LOG=/path/log` - change the provisioning log.

## The launcher

Search the application menu for **BBT OS**, or run:

```bash
bbt-os
```

The launcher is a dark, icon-driven console:

- **Sidebar** - one icon per module with a live action count; click to filter.
- **Tiles** - every action is a tile with its own neon icon, name and one-line
  description. Tile icons live in `/usr/share/bbt-os/icons` (43 hand-drawn
  SVGs, generated by `assets/icons/generate-icons.py`).
- **Search** - filters names, descriptions and keywords across all modules.
- **Footer** - kernel, wireless adapters, PC/SC readiness and `tools N/M`.
- **Doctor** - one click runs `bbt-os-doctor` as root through the polkit bridge.
- **Root access** - privileged tools (`bbt-wifi`, `bbt-ktune`, `bbt-os-doctor`,
  `bbt-os-refresh`, `bbt-smartcard-remote`) start through a root-owned,
  allowlisted `bbt-run` helper (`/usr/libexec/bbt-os/bbt-run`). The polkit rule
  covers only the local, active desktop session, so no new terminal asks for
  the sudo password. SSH sessions and any other program still authenticate
  normally, and the helper refuses to run anything that is not root-owned.

Modules:

- **Web / Recon** - BBT Auto Hunt, Recon workflow, WordPress workflow, and help
  for each tool.
- **Wireless** - Wi-Fi capture + crack wizard, scan, adapter status, crack a
  hash, previous runs, wireless doctor.
- **Android** - APK analysis pipeline, ADB, APK decompile with apktool, JADX
  GUI, Frida, Objection, scrcpy, start/stop MobSF and open its web UI.
- **Windows / AD** - AD workflow, NetExec, Impacket, Evil-WinRM, Responder,
  Enum4linux-ng, BloodHound.py.
- **Smart Card** - readers, ATR/PKCS#15, NFC, NDEF, MIFARE and APDU actions.
- **Access** - public/LAN access link (start, status, stop) and the Windows
  smart card helpers: `SmartCardRelay.exe` exposes a remote reader over VPCD
  and `SmartCardRdp.exe` enables RDP and dumps card info.
- **System** - kernel report, hardware inventory, interfaces, services and the
  health doctor.
- **Reporting** - BBT help, edit `~/scope.txt`, open results, workflow runs,
  wireless runs and recon folders.
- **Updates** - refresh BBT OS, update nuclei templates, update BBT, upgrade
  the system.

Every action opens a terminal (or a native GUI app). Nothing is scanned
automatically. **BBT Auto Hunt** asks for a target URL, a scope file and an
authorization checkbox, then runs:

```bash
bbt -t https://app.example.com -m auto --authorized --scope-file ~/scope.txt
```

Add `--deep` for katana crawling, ffuf, nikto and subfinder.

Check the launcher and tool availability from a shell:

```bash
bbt-os-launcher --check
bbt-os-launcher --version
bbt-os-launcher --check | tail -n 3   # engines, icons, tools, missing
```

## Lock screen and login account

The LightDM greeter uses the BBT OS background and avatar, and the lock dialog
is styled to match (dark panel, neon accent, BBT avatar). Press **Ctrl+Alt+L**
or use the session menu to lock. Locking on suspend is enabled; idle blanking
stays off so long scans are not interrupted. To also lock after idle time:

```bash
xfconf-query -c xfce4-screensaver -p /saver/idle-activation/enabled -n -t bool -s true
xfconf-query -c xfce4-screensaver -p /saver/idle-activation/delay -n -t uint -s 900
```

BBT OS images log in as **bbt**. On an existing Kali install you can create that
account while keeping the current home directory (tools and virtualenvs keep
working) and disable the stock `kali` account:

```bash
git clone https://github.com/A-z-exe/bbt-os.git
cd bbt-os
sudo BBT_NEW_PASS='<your-password>' bash scripts/bbt-os-account.sh
```

The script takes ownership of the home directory for `bbt`, copies the old
group membership, adds `bbt` to `sudo` and `docker`, hides `kali` from the
greeter and disables its shell. Log out and back in as `bbt`; change the
password later with `passwd`.

## Smart card / NFC

`pcscd` runs at boot, so CCID readers (USB or built-in) work as soon as they
are plugged in. In a VM, attach the reader to the guest first
(**VM > Removable Devices**). Use the **Smart Card** group in the launcher or:

```bash
bbt-smartcard                  # readers, ATR, card name and algorithms
bbt-smartcard info             # ATR and supported algorithms
bbt-smartcard certs            # PKCS#15 / PIV certificates
bbt-smartcard nfc-scan         # NFC targets in the field
bbt-smartcard ndef-read        # read an NDEF message from a MIFARE tag
bbt-smartcard ndef-write FILE  # write NDEF (asks for AUTHORIZED)
bbt-smartcard mifare-dump      # mfoc key recovery + dump (asks for AUTHORIZED)
bbt-smartcard apdu 00A40400... # send one APDU (asks for AUTHORIZED)
```

Commands that write to a card ask you to type `AUTHORIZED`; `--authorized`
skips the prompt for scripts. Only use cards and tags you own or have written
authorization to test. Writing to payment cards, government IDs or other
people's credentials is illegal.

## Wireless

`bbt-wifi` is the wireless engine behind the **Wireless** module. It detects
the adapter, checks monitor-mode support, caches nearby access points and picks
the capture method that fits the network you name:

| Network | Method chosen |
| --- | --- |
| WPS advertised | `reaver` PixieWPS, `bully` fallback |
| WPA3 / SAE | `hcxdumptool` SAE/PMKID capture |
| WPA2 / WPA | `hcxdumptool` PMKID, then 4-way handshake |
| WEP | `aireplay-ng` ARP replay + `aircrack-ng` |
| Open | nothing to recover |

```bash
bbt-wifi status                 # adapters, drivers, bands, monitor support
sudo bbt-wifi scan              # active scan -> ~/bbt/wifi/last-scan.tsv
bbt-wifi plan --ssid MyNetwork  # show the tool chain before running it
sudo bbt-wifi attack --ssid MyNetwork --authorized
sudo bbt-wifi attack --ssid MyNetwork --method wps --authorized
sudo bbt-wifi attack --ssid MyNetwork --deauth --authorized   # capped at 3
bbt-wifi crack --hash ~/bbt/wifi/latest/hashes.22000
bbt-wifi captures --open
bbt-wifi doctor
```

In the launcher, open **Wireless > Wi-Fi capture + crack**: pick the network
from the cached scan (or type the SSID), the method label shows what BBT will
use and why, then Start opens a terminal and runs the whole chain as root
through `bbt-run` (no sudo prompt). The attack is scoped to the single BSSID
you picked, deauth is off by default and capped at three attempts, and every run is
saved to `~/bbt/wifi/<ssid>-<time>/` with `summary.md`, `run.log`, captures
and `history.tsv`.

`--method auto` needs no input; the launcher validates the SSID, BSSID and
channel and requires the permission checkbox. `--dry-run` prints the plan
without touching the adapter.

**Virtual machines have no wireless radio.** A built-in PCIe card (for example
an Intel AX201) cannot be passed through to VMware Workstation, so a USB Wi-Fi
adapter with monitor mode and frame injection is required. Supported chipsets:
Atheros AR9271 (`ath9k_htc`), MediaTek MT7612U (`mt76x2u`), Realtek RTL8812AU
or RTL8814AU (`rtl8812au-dkms`). Attach it to the guest first (**VM > Removable
Devices > your adapter > Connect**); if the option is greyed out, power off the
VM, add a USB 3.x (xHCI) controller in VM Settings > USB, then boot again.

```bash
lsusb | grep -iE 'wireless|802.11|atheros|realtek|ralink|mediatek'
printf 'nfc\ncfg80211\nmac80211\n' | sudo tee /etc/modules-load.d/bbt-os.conf
sudo modprobe cfg80211 mac80211
sudo rfkill unblock wifi
bbt-wifi status
```

`bbt-wifi status` names the guest, the module state and the missing driver or
firmware when no adapter shows up.

Only test networks you own or have written permission to test. Deauth against
networks you do not control is illegal in most jurisdictions.

## Access link from anywhere

`bbt-access` starts an authenticated web terminal (ttyd) on `127.0.0.1` and
opens a public https tunnel, so the same link works on a phone, tablet or
another computer. The password is generated once and stored in
`~/.config/bbt/access.env` (mode 600).

```bash
bbt-access start --public              # auto: serveo -> localhost.run -> cloudflare
bbt-access start --public --expire 30  # stop automatically after 30 minutes
bbt-access start --lan                 # local network only, plain HTTP (no TLS)
bbt-access status                      # link, provider and remaining time
bbt-access link                        # print link and credentials again
bbt-access stop
```

- The tunnel provider terminates TLS and sees the traffic, so do not type
  third-party secrets into the session.
- Public sessions stop after 120 minutes by default (`--expire 0` disables).
- Serveo shows a one-time "Continue to Site" page; localhost.run has no
  interstitial but is slower. Cloudflare quick tunnels are blocked on some
  networks and are tried last.
- On Android or iOS open the link, sign in, then use the browser menu and
  "Add to Home Screen" to keep it as an app icon.
- `bbt-access` works without root; the ttyd and cloudflared binaries are
  fetched into `~/.local/bin` on first use.

### Remote card reader over VPCD

When the card reader sits in a Windows machine on the LAN, `SmartCardRelay.exe`
turns it into a network reader. It runs on Windows, opens the real reader
through winscard and speaks the Virtual Smart Card Protocol (VPCD) on TCP
35963 and 35964 (the driver has two Lun slots and dials `CHANNELID + Lun`);
Kali's `libifdvpcd` dials them, so the card shows up as a local PC/SC reader:

```
Windows: SmartCardRelay.exe   (listens 35963-35964, firewall limited to 192.168.1.158)
Kali:    bbt-smartcard-remote setup 192.168.1.176
```

`setup` installs `vsmartcard-vpcd` and writes `/etc/reader.conf.d/vpcd`:

```
FRIENDLYNAME "BBT Remote Card"
DEVICENAME   192.168.1.176:0x8C7B
LIBPATH      /usr/lib/pcsc/drivers/serial/libifdvpcd.so
CHANNELID    0x8C7B
```

A `host:port` DEVICENAME makes the driver connect out; `/dev/null:port` makes
it listen for a vpicc client, so the default file is restored from the
launcher's **Stop remote card** action. After setup, `pcsc_scan -r`,
`opensc-tool -a`, `pkcs11-tool` and `bbt-smartcard` all operate on the real
remote card (ATR, APDU, PIN prompts). Start the relay first, keep it running
while the card is in use, and close it when finished.

The driver has two Lun slots and dials `CHANNELID + Lun`, so the relay listens
on 35963 **and** 35964; serving only the first port makes pcscd block on the
second connection and abort. The overlay also installs
`/etc/polkit-1/rules.d/50-bbt-os-pcsc.rules`: pcscd rejects local desktop
clients on this image even though the action defaults to `allow_active=yes`.
The rule allows local sessions only, so SSH logins stay denied.

### Windows smart card helper

The **Access** group also exports `SmartCardRdp.exe` and `SmartCardRelay.exe`
(sources in `payloads/windows/`) to `~/bbt/payloads` so they can be copied to a
Windows machine with the card reader. `SmartCardRdp.exe` enables RDP and dumps
card info; double-click it (UAC prompt) to:

1. enable RDP on TCP 3389 with a firewall rule named `BBT-RDP` and start
   `TermService`;
2. run `certutil -scinfo` and save the readers, ATR and certificates to
   `smartcard-info.txt` on the desktop;
3. print the machine IPv4 address.

Reading certificates does not ask for a PIN. Use `SmartCardRdp.exe off` when
you are done to close port 3389 again; the service is left running so active
sessions are not dropped. The exe targets .NET 2.0/3.5, which Windows 7 ships
by default. RDP needs an account with a password, and Windows 7 is end of life,
so keep the port open only for the session you need.

## Android devices and recovery

`bbt-android-recovery` works on the phone itself, not the APK: it reports the
device state, copies data off an authorized phone, clears a screen lock without
touching user data when the phone is already rooted, and prints the Linux-phone
password-recovery steps.

```bash
bbt-android-recovery status     # model, Android version, encryption, root, lock option
bbt-android-recovery plan       # what is possible without wiping
bbt-android-recovery pull --dest ~/bbt/android/case01 --i-own-this-device
bbt-android-recovery unlock --i-own-this-device
bbt-android-recovery linux      # postmarketOS, PinePhone, Librem 5
```

| Device state | Lock removal without data loss |
| --- | --- |
| ADB already authorized + root | `unlock` clears the credential with `locksettings`; data stays |
| ADB authorized, no root | Not supported; `pull` copies photos and documents |
| ADB unauthorized, or rebooted and never unlocked | Encrypted `/data` keeps ADB away; vendor service or proof of purchase only |
| Locked bootloader | Unlocking it wipes the phone; the helper never does it |
| Linux phone | Reset the account password offline; a LUKS disk still needs its passphrase |

The launcher exposes the same flow under **Android -> Device recovery** (status,
plan, copy data, remove lock, Linux phone). Every command except `status`,
`plan`, `linux` and `help` needs `--i-own-this-device`; the helper never wipes,
flashes, unlocks a bootloader or runs an exploit.

## Matched workflows

`bbt-workflow` chains the tools that fit together instead of leaving them as
separate commands. Every web and AD chain resolves the host and refuses it
unless it is inside the scope file.

```bash
bbt-workflow list
bbt-workflow web --target example.com --scope ~/scope.txt --authorized
bbt-workflow web --target app.example.com --scope ~/scope.txt --deep --authorized
bbt-workflow wordpress --url https://blog.example.com --scope ~/scope.txt --authorized
bbt-workflow android --apk ~/Downloads/app.apk
bbt-workflow ad --dc 10.0.0.10 --domain corp.local --scope ~/scope.txt --authorized
```

| Chain | Steps |
| --- | --- |
| `web` | subfinder -> httpx -> katana -> nuclei (in-scope hosts only) |
| `wordpress` | wpscan -> nuclei wordpress tags |
| `android` | apktool -> jadx -> endpoint and secret extraction -> `summary.md` |
| `ad` | nmap DC ports -> enum4linux-ng (passive, no credential attacks) |

Add `--dry-run` to print the exact commands. Runs are written to
`~/bbt/runs/<chain>-<target>-<time>/` with logs and `summary.md`.

## Autonomous attack chain (`bbt-auto`)

`bbt-auto` is the one-command "attack → verify → report" entry point. It
detects what the target is (or accepts `--mode`) and runs the matching chain:

| Target | Chain |
| --- | --- |
| website / domain / URL | subfinder → httpx → whatweb/sslscan → katana (deep) → nuclei/dalfox/nikto/ffuf/commix → `bbt-audit` + `bbt-surface` → threat-intel correlation + CVE template checks → BBT engine `-m auto` → `bbt-exploit` safe PoCs → report |
| IP / internal CIDR / AD | nmap host discovery + service/version scan → web checks on discovered HTTP(S) ports → SMB/LDAP enumeration (`enum4linux-ng`) → IoT/OT probes → threat-intel correlation → BBT engine → report |
| smart home / IoT / ICS | nmap plus read-only probes: Home Assistant API, LuCI/OpenWrt, ONVIF, MQTT anonymous CONNECT, RTSP OPTIONS, Modbus/S7/TR-069/BACnet exposure |
| local system | read-only host audit: listeners, sudo rights, SUID, file capabilities, docker/lxd/disk groups, UID 0 accounts, SSH config, cron permissions; concrete issues are marked **CONFIRMED** |
| APK | `bbt-workflow android`: apktool + jadx, endpoints and hard-coded secret candidates |

```bash
# website (must be inside the scope file)
bbt-auto --target https://app.example.com --scope ~/scope.txt --authorized

# internal network or single host
bbt-auto --target 192.168.1.0/24 --scope ~/scope.txt --authorized --deep

# this machine (read-only self audit)
bbt-auto --target local --authorized

# APK
bbt-auto --target ~/samples/app.apk --authorized

# options: --mode web|network|iot|system|android, --quick, --deep,
#          --rate N, --no-bbt, --no-intel, --dry-run, --out DIR
```

Every run writes `~/bbt/runs/auto-<class>-<target>-<time>/` (symlinked as
`~/bbt/runs/latest`) with `findings.tsv`, raw tool output and:

- `report/report.md` — engagement metadata, severity table, confirmed findings
  with evidence, high-signal candidates, exploitation report, engine/audit
  reports, raw attack surface and a reporting checklist.
- `report/findings.json` — machine-readable findings.

Scan depth is tiered so every mode finishes in bounded time:

| Mode | Nuclei template set | BBT engine | Best for |
| --- | --- | --- | --- |
| `--quick` | high/critical `exposure,config,misconfig` (~1.4k requests) | skipped | fast first pass |
| default | medium/high/critical `exposure,config,misconfig` (~3.7k) | no crawl, bounded paths/pages | routine runs |
| `--deep` | full template corpus, all severities | full crawl + optional tools | dedicated engagements |

Soft-404 / SPA fallback responses are neutralised: `bbt-audit` and `bbt-surface`
compare each candidate path against a nonexistent-path baseline and require the
expected content signature, so a single-page app that returns its index page for
every URL no longer produces dozens of fake "exposed .git/.env" findings.
Verified surface artifacts (exposed files, source maps, secret candidates) are
imported into the unified findings table.

The launcher exposes it as **Web / Recon → BBT Auto Attack**. Only use it
against systems you own or have explicit written permission to test; web,
network and IoT targets must be listed in the scope file and every run requires
the authorization checkbox / `--authorized`.

### Threat intelligence (`bbt-intel`)

Newly published vulnerabilities are pulled from the **Exploit-DB RSS feed** and
the **CISA Known Exploited Vulnerabilities (KEV)** catalog into a local cache
(`~/.cache/bbt-intel`). `bbt-auto` correlates the collected fingerprint
(httpx/httpx-toolkit tech, whatweb, sslscan, nmap service versions, open ports)
against that catalog and:

- adds each match as a candidate finding with its Exploit-DB/KEV reference and CVE;
- actively checks matched CVE IDs with nuclei's safe CVE templates (`-id CVE-…`);
- writes `recon/intel-matches.md`, shown in the report under *Recent public exploit intelligence*.

```bash
bbt-intel sync                 # fetch latest Exploit-DB + CISA KEV (also run by bbt-os-refresh)
bbt-intel status               # cache state
bbt-intel list --since 90d     # recent entries (--feed edb|kev|all, --type webapps, --cve ...)
bbt-intel show EDB-52705       # metadata for an entry (no exploit code is downloaded/run)
bbt-intel match --tech "Keycloak 26.7.2, Apache Tomcat 9.0" --kev-days 180
bbt-intel match --tech-file <(httpx -l hosts.txt -tech-detect -silent) --format markdown
```

`bbt-intel` never downloads or executes Exploit-DB exploit code; matches are
version/technology candidates that still need a safe version check or manual PoC
before being reported. Use **Updates → Sync threat intel (Exploit-DB + KEV)** in
the launcher to refresh the cache.

## Surface audit

`bbt-surface` is the deliberate, low-noise counterpart to the chains: a few
GET requests against one in-scope host, with every redirect re-checked against
the scope file so the tool never follows a hop off-target.

```bash
bbt-surface --target https://app.example.com --scope ~/scope.txt --authorized
bbt-surface --target https://app.example.com --scope ~/scope.txt --timeout 20 --authorized
```

| Step | What it records |
| --- | --- |
| Response | status, size, final headers, redirect chain |
| Headers | missing CSP, HSTS, XFO, nosniff, Referrer-Policy, Permissions-Policy; cookies without Secure/HttpOnly/SameSite |
| Discovery | `robots.txt`, `sitemap.xml`, `security.txt`, `.git/HEAD`, `.git/config`, `.env`, `.env.local`, `package.json`, `composer.json`, `.DS_Store`, `phpinfo.php`, Swagger (`api-docs`, `swagger-ui.html`, `v2/api-docs`), Spring `actuator/health` / `actuator/env`, `.svn/entries`, directory listings (`ftp/`, `backup/`, `uploads/`). Every candidate is compared with an unknown-path baseline and requires the expected content signature, so SPA soft-404 pages are not reported. Product fingerprints trigger extra read-only probes (e.g. unauthenticated Juice Shop `application-version` / `application-configuration`). |
| JavaScript | `sourceMappingURL` references, external API hosts, secret patterns (AWS, Google, GitHub, Slack, JWT, private keys); referenced source maps probed for `200` with a JSON `"mappings"` signature |
| Report | `summary.md` with a prefilled title/severity/steps/evidence/impact/remediation skeleton |

Scope entries may be hosts (`app.example.com`, `*.example.com`) or full URLs.
A URL with a path authorizes only that prefix: `https://api.example.com/srv/app`
does not unlock the rest of the host, and redirects to any other prefix are
recorded as `redirect-left-scope` instead of followed.

```bash
bbt-surface --scope ~/scope.txt --check-scope https://api.example.com/srv/app/items
```

Signals are written to `findings.txt` and clearly marked as *to verify*; the
tool never claims a vulnerability on its own. Output goes to
`~/bbt/runs/surface-<host>-<time>/` and `~/bbt/runs/latest-surface`.

When `bbt-auto` runs `bbt-exploit`, findings from nuclei/dalfox/commix are
verified by the safe templates in `exploit-templates/`:
`generic-poc.sh` compares the matched URL against an unknown-path baseline,
requires a content signature (env file, git metadata, Prometheus metrics,
Swagger/OpenAPI, source map, phpinfo, archive/SQL dump, plain-text config, …)
and only then writes `CONFIRMED`. Nikto observations are no longer fed into the
verifier, and INFO-only captures are kept as evidence instead of polluting the
findings table.

## Web security audit (passive)

`bbt-audit` runs a safe, scope-gated passive security audit against an
authorized web target — no exploitation, no injection, no brute force. It
checks TLS configuration, security headers, cookie flags, redirect behaviour
(HTTP→HTTPS), sensitive paths (`.git/`, `.env`, `api/`, `vendor/`, admin
panels), information disclosure (`Server`, `X-Powered-By`), and discovery files
(`robots.txt`, `sitemap.xml`). Every request is scoped; redirect chains that
leave scope abort that branch. Output is a Markdown report with a coloured
summary table (🔴 🟠 🟡 🟢) and a `run` directory with raw evidence.

```bash
# Audit a target, print report to stdout and save to ~/bbt/audit-<host>-<time>/
bbt-audit --target https://app.example.com --scope ~/scope.txt --authorized

# Save report to a custom directory
bbt-audit --target sasilver.ir --scope ~/scope.txt --authorized --outdir ~/bbt

# Check if a URL is inside scope without auditing
bbt-audit --check-scope https://api.example.com/srv/app/items --scope ~/scope.txt
```

| Check | What it verifies |
| --- | --- |
| TLS | certificate subject/issuer/expiry, days remaining (<14 days = ⚠️) |
| Redirects | HTTP serves content (🔴) vs 301/302 to HTTPS (✅); no HSTS warning |
| Headers | HSTS, CSP, X-Frame-Options, nosniff, Referrer-Policy, Permissions-Policy, X-XSS-Protection |
| Cookies | Secure, HttpOnly, SameSite flags on every `Set-Cookie` |
| Info disclosure | `Server`, `X-Powered-By` — warns if backend version exposed |
| Sensitive paths | `.git/HEAD`, `.env`, `api/`, `vendor/`, `admin/login.php`, `phpmyadmin/`, etc. (200=🔴, 403=✅) |
| Discovery | `robots.txt`, `sitemap.xml` presence |

Reports are written to `~/bbt/audit-<host>-<time>/report.md` and symlinked
as `~/bbt/runs/latest-audit`. The launcher has **Audit → Web security audit**,
**Audit → Audit with report output**, and **Audit → Open audit reports**.

## Login form testing (authorized only)

`bbt-credtest` wraps thc-hydra's `http-post-form` / `https-post-form` module
behind the same scope and authorization gate as `bbt-audit`. The target must
match `--scope` and `--authorized` (or typing `AUTHORIZED`) is required before
any attempt is sent. Defaults are deliberately slow (`-t 1 -W 3`, one login)
and every run writes hydra's raw output plus `report.md` under
`~/.local/state/bbt-credtest/`.

```bash
# Test one login against an authorized in-scope form (HTTP or HTTPS derived from URL)
bbt-credtest --target https://app.example.com/login --scope ~/scope.txt \
  --authorized --login admin --wordlist ~/Desktop/crunch_list.txt

# Route through Tor (proxychains4) or a specific SOCKS proxy
bbt-credtest --target https://app.example.com/login --scope ~/scope.txt \
  --authorized --login admin --tor
bbt-credtest --target https://app.example.com/login --scope ~/scope.txt \
  --authorized --login admin --proxy socks5://127.0.0.1:9050

# Check scope only (exit 1 when outside scope)
bbt-credtest --check-scope https://app.example.com/login --scope ~/scope.txt
```

Tune the form with `--user-field`, `--pass-field`, `--fail-string`,
`--form-params`, `--form-path`, `--logins FILE`, `-t/--tasks` and
`--wait`. Only test login forms you own or are explicitly authorized to test.

## Bounty workspace

`bbt-bounty` is the part that turns a run into income: one folder per program,
a gate that blocks submissions the program will reject, and a ledger that shows
what was submitted, accepted and paid.

```bash
bbt-bounty init --program spara --scope ~/scope.txt --authorized --test-ip 203.0.113.7 --currency IRR
bbt-bounty new --title "IDOR in link statistics" --target https://app.example.com/stats/123
bbt-bounty check ~/bbt/bounty/spara/reports/2026-11-08-idor.md
bbt-bounty submit ~/bbt/bounty/spara/reports/2026-11-08-idor.md --status accepted --bounty 8500000
bbt-bounty status
```

| Command | Purpose |
| --- | --- |
| `init` | creates `~/bbt/bounty/<slug>/` with a copy of the scope, a report template and an empty ledger; needs `--authorized` |
| `new` | scaffolds a report with target, CVSS, test IP and required sections, and refuses targets outside the scope |
| `check` | blocks missing scope match, missing `Test IP`, missing sections, missing evidence files, scanner-only output, duplicate title+target, invalid CVSS, and (profile `ravro`) headers, TLS, brute force, DoS, WordPress, version and CORS-without-exploit findings |
| `submit` | re-runs the gate, copies the report into the program and appends date, id, status, severity, score, bounty, currency and target to `ledger.tsv` |
| `status` | report counts by status, acceptance rate and paid total/average |
| `cvss` | CVSS v3.1 base score and severity from a vector, so the declared severity matches the score |

Only reports that pass the gate are recorded, and `--force` is available for a
deliberate override. The tool never contacts a target and never invents data.

## Kernel and drivers

`modules/kernel.sh` installs DKMS build tools, Wi-Fi/NFC firmware, wireless
regdb, `iw`, `rfkill`, `usbutils`, `pciutils`, `ethtool` and open-vm-tools,
loads `nfc`, `cfg80211` and `mac80211` at boot, unblocks the radio and reports
whether a wireless or NFC device is visible.

```bash
bbt-os-doctor                  # kernel section shows the live state
uname -r
ls /usr/src/linux-headers-*
```

Kali sometimes publishes headers for a newer kernel than the one that is
running. When no headers exist for the running kernel, the module installs the
newest available `linux-headers-*kali-amd64` and notes that DKMS modules build
after rebooting into the matching kernel. The module never removes a kernel.

### Scan tuning

`bbt-ktune` raises socket, backlog, ephemeral-port and conntrack limits that
matter when nmap, masscan, ffuf or nuclei open thousands of connections at
once. It is read-only by default and reversible:

```bash
bbt-ktune                      # current vs recommended values
bbt-ktune --plan               # the exact sysctl drop-in
sudo bbt-ktune --apply         # backs up old values, writes /etc/sysctl.d/90-bbt-scan.conf
sudo bbt-ktune --revert        # restores the newest backup and removes the drop-in
```

Only limits are raised. SYN cookies, `rp_filter`, ASLR and every other
protection stay enabled; the tuner never disables a security control to gain
throughput. Values that the running kernel does not expose (for example
conntrack without the module) are skipped.

## Health doctor

```bash
bbt-os-doctor                  # full report
bbt-os-doctor --summary        # one line: pass/warn/fail, wifi, kernel
bbt-os-doctor --json           # machine-readable
sudo bbt-os-doctor --fix       # install missing packages and repair data
```

It checks the kernel, services, network adapters, every tool group and the
data/integration files (scope, wordlists, hashcat rules, run directories).

## MobSF

MobSF runs in Docker:

```bash
mobsf start      # start the container on http://127.0.0.1:8000
mobsf status
mobsf logs
mobsf stop
```

The first install pulls `opensecurity/mobile-security-framework-mobsf`. If the
pull failed (network/VPN), run:

```bash
sudo docker pull opensecurity/mobile-security-framework-mobsf:latest
```

Your user is added to the `docker` group; log out and back in once to use
Docker without `sudo`.

## BBT Toolkit

BBT is cloned to `~/tools/BugBountyToolkit` and installed in a local virtual
environment. Use it from a terminal:

```bash
cat > ~/scope.txt <<'EOF'
example.com
*.example.com
EOF

~/tools/BugBountyToolkit/.venv-sys/bin/python -m bbt \
  -t https://app.example.com -m auto --authorized \
  --scope-file ~/scope.txt --deep --rate 10
```

`-m auto` refuses to run without `--authorized` and a scope file. It never
automatically exploits anything; sqlmap only verifies injection and PoCs are
verification-only. The `bbt` wrapper is also added to `~/.local/bin`.

## Double-click installers

`.deb`, `.rpm`, `.AppImage`, `.run`, `.sh` and generic executable files open
with the BBT OS installer. Everything uses zenity dialogs and a graphical
polkit password prompt, so no terminal window is needed:

| File | What happens |
| --- | --- |
| `.deb` | Confirmation dialog, then `apt-get install` via polkit (`pkexec`) with a progress dialog and result/error message. |
| `.rpm` | Same flow using `alien -i` (requires the `alien` package). |
| `.AppImage` | Copied to `~/Applications`, an extract-and-run wrapper is created and a menu entry is added (no libfuse2 required). |
| `.run` | Choose Administrator (system-wide, via polkit) or Current user, then it runs with a progress dialog. |
| `.sh` | Same as `.run`, executed with `bash`. |
| other executable | Detected by MIME type and handled like `.run`. |

If zenity is unavailable in a graphical session, the installer falls back to a
terminal window; without a display it runs directly in the current shell.

From a shell:

```bash
bbt-os-install-file --dry-run ~/Downloads/example.deb
bbt-os-install-file ~/Downloads/example.deb
```

## Performance tuning

`bbt-os-tune` runs automatically during install and refresh, and is also
available from the launcher (**System > Auto performance tune**) or the shell:

```bash
bbt-os-tune --status        # show detected profile and current values
sudo bbt-os-tune --apply    # system + desktop tuning now
bbt-os-tune --user-only     # only XFCE session tuning (no root)
sudo bbt-os-tune --revert   # remove tuning files / restore defaults
```

What it applies (idempotent, safe on any Kali machine):

- **Memory / network sysctl** in `/etc/sysctl.d/90-bbt-os-performance.conf`
  (swappiness, vfs_cache_pressure, dirty ratios, autogroup, somaxconn, TCP
  fast-open, and BBR when the kernel supports it).
- **CPU governor** set to `performance` when available.
- **Disk I/O scheduler** via `/etc/udev/rules.d/60-bbt-os-iosched.rules`
  (`none` for SSDs/VM disks, `mq-deadline` for rotational disks).
- **Transparent huge pages** set to `madvise`.
- **XFCE session**: disables the compositor on VMware, software rendering
  (llvmpipe/zink) or low-memory machines to cut Xorg CPU usage.
- Persistent boot service `bbt-os-tune.service` and login autostart
  `bbt-os-tune.desktop`, so the settings survive reboots on any device.

## Refresh

```bash
sudo bbt-os-refresh
```

This runs `apt update`, upgrades packages, refreshes nuclei templates, WPScan,
ExploitDB, nmap scripts and pipx tools, updates the BBT checkout, refreshes the
wireless and workflow engines, reinstalls the icon set and reapplies the
desktop assets. Use `--no-upgrade` to skip the distro upgrade, or
`--no-web`, `--no-android`, `--no-windows`, `--no-mobsf`, `--no-bbt`,
`--no-desktop`, `--no-boot`, `--no-lock`, `--no-smartcard`, `--no-kernel`,
`--no-wifi`, `--no-workflows`, `--no-audit` to skip a group.

## Uninstall

```bash
sudo bash uninstall.sh
```

This removes the launcher, wallpaper, desktop entries, wrappers and branding,
restores the original identity files and boot artwork from
`/var/backups/bbt-os`, and sets the Kali Plymouth/GRUB theme back. Installed
apt tools and the BBT Toolkit checkout are intentionally left in place.

## Cursor is not visible (VMware)

BBT OS installs `xinput`, `x11-xserver-utils`, the Adwaita cursor theme, an
autostart `xsetroot -cursor_name left_ptr`, and a `SWcursor` Xorg fallback.
If the pointer is still invisible after a logout/login:

1. VMware: **VM > Settings > Display** and disable **Accelerate 3D graphics**
   (or set `mks.enable3d = "FALSE"` in the `.vmx` file while the VM is off).
2. Ensure VMware Tools is running: `systemctl status open-vm-tools`.
3. Re-run `sudo bash provision.sh` and log out/in.

## Layout

```text
install.sh              installer entry point (sudo)
provision.sh            full provisioning
refresh.sh              package + database + toolkit refresh
uninstall.sh            remove the overlay, restore identity
VERSION                 build identity
AUTHORS.md, LICENSE     developer and license
assets/                 launcher icon, wallpaper, login art, Plymouth splash, GRUB art
assets/icons/           43 neon SVG launcher icons + generator
branding/               issue, issue.net, motd
menu/                   GTK launcher and desktop entry
modules/                web, wifi, workflows, kernel, android, windows, smartcard, mobsf, bbt, audit, desktop, lockscreen, branding, boot
packages/               apt package manifests per tool group
payloads/windows/       SmartCardRdp/SmartCardRelay.exe helpers, sources and manifests
scripts/                bbt-wifi, bbt-workflow, bbt-surface, bbt-auto, bbt-intel, bbt-credtest, bbt-bounty, bbt-access, bbt-ktune, bbt-android-recovery, bbt-os-doctor, wallpaper, cursor, account, smart card, installer, MobSF helper
share/                  AppImage and .run MIME definitions
```

## License

MIT - see [LICENSE](LICENSE). Kali Linux and its tooling keep their own
licenses; BBT OS is an independent community overlay and is not endorsed by
OffSec.

## Author

[AmirHossein Zarei](https://a-z-exe.github.io/) — [GitHub](https://github.com/A-z-exe)
