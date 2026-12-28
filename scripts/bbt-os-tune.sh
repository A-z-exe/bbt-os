#!/usr/bin/env bash
# bbt-os-tune - automatic performance tuning for BBT OS.
#
# Detects the device (VM / laptop / low-memory / software rendering) and
# applies safe, reversible performance settings:
#   * sysctl (memory, scheduler, network)
#   * CPU frequency governor
#   * disk I/O scheduler (SSD vs HDD)
#   * transparent huge pages
#   * XFCE compositor/animation settings for the desktop user
#   * persistent boot service and login autostart
#
# Usage: bbt-os-tune [--status] [--boot] [--user-only] [--revert]
#                    [--target-user USER] [--quiet] [--dry-run]
set -uo pipefail

ORIG_ARGS=("$@")
SELF="bbt-os-tune"
ACTION="apply"
MODE="all"          # all | boot | user-only
QUIET=0
DRY_RUN=0
TARGET_USER_ARG=""

SYSCTL_FILE="/etc/sysctl.d/90-bbt-os-performance.conf"
UDEV_FILE="/etc/udev/rules.d/60-bbt-os-iosched.rules"
SERVICE_FILE="/etc/systemd/system/bbt-os-tune.service"
AUTOSTART_FILE="/etc/xdg/autostart/bbt-os-tune.desktop"

say()  { [ "$QUIET" = 1 ] || printf '[*] %s\n' "$*"; }
ok()   { [ "$QUIET" = 1 ] || printf '    OK  %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }

usage() {
    cat <<'EOF'
Usage: bbt-os-tune [options]

  --status            show detected hardware and current tuning (no changes)
  --apply             apply system + desktop tuning (default)
  --boot              apply only system tuning (used by the boot service)
  --user-only         apply only XFCE session tuning for the desktop user
  --revert            remove BBT OS tuning files and restore defaults
  --target-user USER  apply session settings for USER
  --quiet             only print warnings
  --dry-run           print what would be done without changing anything

The tool is idempotent. Non-root --apply/--revert asks for administrator
rights with pkexec (GUI prompt) or sudo.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --status) ACTION="status" ;;
        --apply) ACTION="apply" ;;
        --boot) ACTION="apply"; MODE="boot" ;;
        --user-only) ACTION="apply"; MODE="user-only" ;;
        --revert) ACTION="revert" ;;
        --target-user) shift; TARGET_USER_ARG="${1:-}" ;;
        --target-user=*) TARGET_USER_ARG="${1#*=}" ;;
        --quiet|-q) QUIET=1 ;;
        --dry-run|-n) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'bbt-os-tune: unknown option %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

self_path=$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")

needs_root=0
if [ "$ACTION" != "status" ] && [ "$DRY_RUN" = 0 ]; then
    [ "$MODE" = "user-only" ] || needs_root=1
fi
if [ "$needs_root" = 1 ] && [ "$(id -u)" -ne 0 ]; then
    if [ "$DRY_RUN" = 0 ] && [ -n "${DISPLAY:-}" ] && command -v pkexec >/dev/null 2>&1; then
        exec pkexec bash "$self_path" "${ORIG_ARGS[@]}"
    fi
    if [ "$DRY_RUN" = 0 ] && command -v sudo >/dev/null 2>&1; then
        exec sudo bash "$self_path" "${ORIG_ARGS[@]}"
    fi
    printf '%s: administrator rights required for this action\n' "$SELF" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# hardware profile detection
# ---------------------------------------------------------------------------
mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null || echo 0)
mem_mib=$((mem_kb / 1024))
cpus=$(nproc 2>/dev/null || echo 1)

is_vm=0
if [ -e /sys/module/vmwgfx ] \
    || grep -qiE 'vmware|qemu|kvm|virtualbox|innotek|hyper-v|bochs|xen|parallels' \
        /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name /sys/class/dmi/id/bios_vendor 2>/dev/null \
    || grep -qi 'hypervisor' /proc/cpuinfo 2>/dev/null; then
    is_vm=1
fi

is_lowmem=0
if [ "$mem_kb" -gt 0 ] && [ "$mem_kb" -lt 6291456 ]; then
    is_lowmem=1
fi

is_laptop=0
if [ -d /sys/class/power_supply ]; then
    for bat in /sys/class/power_supply/BAT*; do
        [ -d "$bat" ] && is_laptop=1
    done
fi

software_render=0
if command -v glxinfo >/dev/null 2>&1; then
    if glxinfo -B 2>/dev/null | grep -qiE 'llvmpipe|softpipe|swrast|zink'; then
        software_render=1
    fi
elif [ "$is_vm" = 1 ]; then
    software_render=1
fi

if [ "$is_lowmem" = 1 ]; then
    profile="low-memory"
elif [ "$is_vm" = 1 ]; then
    profile="vm"
elif [ "$is_laptop" = 1 ]; then
    profile="laptop"
else
    profile="desktop"
fi

# ---------------------------------------------------------------------------
# user / session helpers
# ---------------------------------------------------------------------------
detect_desktop_user() {
    local u=""
    if [ -n "$TARGET_USER_ARG" ]; then
        u="$TARGET_USER_ARG"
    elif [ -n "${PKEXEC_UID:-}" ]; then
        u=$(getent passwd "$PKEXEC_UID" | cut -d: -f1)
    elif [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        u="$SUDO_USER"
    elif [ "$(id -u)" -ne 0 ]; then
        u=$(id -un)
    else
        for cand in bbt kali; do
            if id "$cand" >/dev/null 2>&1; then u="$cand"; break; fi
        done
        [ -n "$u" ] || u=$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)
    fi
    printf '%s' "$u"
}

desktop_user="$(detect_desktop_user)"
desktop_home=""
desktop_uid=""
if [ -n "$desktop_user" ]; then
    desktop_home=$(getent passwd "$desktop_user" | cut -d: -f6)
    desktop_uid=$(id -u "$desktop_user" 2>/dev/null || true)
fi

has_desktop_session() {
    [ -n "$desktop_user" ] && [ -n "$desktop_home" ] && [ -n "$desktop_uid" ] \
        && [ -S "/run/user/$desktop_uid/bus" ] && [ -d "$desktop_home" ]
}

run_in_desktop_session() {
    if [ "$(id -u)" -eq 0 ] && [ "$desktop_user" != "root" ]; then
        runuser -u "$desktop_user" -- env \
            HOME="$desktop_home" \
            DISPLAY="${DISPLAY:-:0}" \
            XAUTHORITY="$desktop_home/.Xauthority" \
            XDG_RUNTIME_DIR="/run/user/$desktop_uid" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$desktop_uid/bus" \
            PATH="$desktop_home/.local/bin:/usr/local/bin:/usr/bin:/bin" \
            "$@"
    else
        "$@"
    fi
}

xfset() {
    local channel=$1 prop=$2 type=$3 value=$4
    [ "$DRY_RUN" = 1 ] && { say "would set $channel $prop=$value"; return 0; }
    run_in_desktop_session xfconf-query -c "$channel" -p "$prop" -t "$type" -s "$value" 2>/dev/null \
        || run_in_desktop_session xfconf-query -c "$channel" -p "$prop" -n -t "$type" -s "$value" 2>/dev/null \
        || true
}

# ---------------------------------------------------------------------------
# system tuning
# ---------------------------------------------------------------------------
write_file() {
    local path=$1 content=$2
    if [ "$DRY_RUN" = 1 ]; then
        say "would write $path"
        return 0
    fi
    mkdir -p "$(dirname "$path")"
    printf '%s' "$content" >"$path"
    chmod 644 "$path" 2>/dev/null || true
}

bbr_available() {
    grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null
}

apply_sysctl() {
    local swappiness=10 content
    [ "$is_lowmem" = 1 ] && swappiness=20
    content="# Generated by BBT OS bbt-os-tune - do not edit by hand.
vm.swappiness = $swappiness
vm.vfs_cache_pressure = 50
vm.dirty_background_ratio = 5
vm.dirty_ratio = 15
kernel.sched_autogroup_enabled = 1
net.core.somaxconn = 4096
net.ipv4.tcp_fastopen = 3
"
    if bbr_available; then
        content+="net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
"
    fi
    write_file "$SYSCTL_FILE" "$content"
    if [ "$DRY_RUN" = 0 ]; then
        sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || {
            while IFS= read -r line; do
                case "$line" in \#*|"") continue ;; esac
                sysctl -q -w "$line" >/dev/null 2>&1 || true
            done <<<"$content"
        }
    fi
    say "applied sysctl profile (swappiness=$swappiness, bbr=$([ "$(bbr_available && echo 1 || echo 0)" = 1 ] && echo on || echo off))"
}

apply_cpu_governor() {
    local gov_file avail pref current changed=0
    for gov_file in /sys/devices/system/cpu/cpu*/cpufreq/scaling_available_governors; do
        [ -r "$gov_file" ] || continue
        avail=$(cat "$gov_file" 2>/dev/null || true)
        for pref in performance schedutil ondemand conservative powersave; do
            case " $avail " in
                *" $pref "*)
                    current=$(cat "${gov_file%scaling_available_governors}scaling_governor" 2>/dev/null || true)
                    if [ "$current" != "$pref" ]; then
                        if [ "$DRY_RUN" = 1 ]; then
                            say "would set CPU governor to $pref"
                        else
                            echo "$pref" >"${gov_file%scaling_available_governors}scaling_governor" 2>/dev/null || continue
                        fi
                        changed=1
                    fi
                    break
                    ;;
            esac
        done
    done
    if [ "$changed" = 1 ]; then
        say "CPU governor set to performance (or best available)"
    else
        say "CPU governor already optimal"
    fi
}

apply_thp() {
    local f val
    for f in /sys/kernel/mm/transparent_hugepage/enabled /sys/kernel/mm/transparent_hugepage/defrag; do
        [ -w "$f" ] || continue
        if [ "$DRY_RUN" = 1 ]; then
            say "would set $f to madvise"
        else
            echo madvise >"$f" 2>/dev/null || true
        fi
    done
}

apply_io_scheduler() {
    local dev name rot avail sched chosen
    write_file "$UDEV_FILE" "# Generated by BBT OS bbt-os-tune - SSD/HDD scheduler defaults.
ACTION==\"add|change\", KERNEL==\"sd[a-z]|vd[a-z]|xvd[a-z]|mmcblk[0-9]\", ATTR{queue/rotational}==\"0\", ATTR{queue/scheduler}=\"none\", ATTR{queue/read_ahead_kb}=\"128\"
ACTION==\"add|change\", KERNEL==\"sd[a-z]|vd[a-z]|xvd[a-z]|mmcblk[0-9]\", ATTR{queue/rotational}==\"1\", ATTR{queue/scheduler}=\"mq-deadline\", ATTR{queue/read_ahead_kb}=\"256\"
"
    for dev in /sys/block/sd* /sys/block/vd* /sys/block/xvd* /sys/block/mmcblk* /sys/block/nvme*n*; do
        [ -d "$dev/queue" ] || continue
        name=${dev##*/}
        rot=$(cat "$dev/queue/rotational" 2>/dev/null || echo 1)
        avail=$(cat "$dev/queue/scheduler" 2>/dev/null || true)
        [ -n "$avail" ] || continue
        chosen=""
        if [ "$rot" = "0" ]; then
            for pref in none mq-deadline; do
                case " $avail " in *"$pref"*|*"[$pref]"*) chosen=$pref; break ;; esac
            done
        else
            for pref in bfq mq-deadline; do
                case " $avail " in *"$pref"*|*"[$pref]"*) chosen=$pref; break ;; esac
            done
        fi
        [ -n "$chosen" ] || continue
        if [ "$DRY_RUN" = 1 ]; then
            say "would set scheduler $name -> $chosen"
        else
            echo "$chosen" >"$dev/queue/scheduler" 2>/dev/null || true
            if [ "$rot" = "0" ]; then
                echo 128 >"$dev/queue/read_ahead_kb" 2>/dev/null || true
            else
                echo 256 >"$dev/queue/read_ahead_kb" 2>/dev/null || true
            fi
        fi
        say "I/O scheduler $name -> $chosen"
    done
}

ensure_service() {
    local content
    content="[Unit]
Description=BBT OS performance tuning
After=local-fs.target
ConditionPathExists=/usr/local/bin/bbt-os-tune

[Service]
Type=oneshot
ExecStart=/usr/local/bin/bbt-os-tune --boot --quiet
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
"
    write_file "$SERVICE_FILE" "$content"
    if [ "$DRY_RUN" = 0 ] && command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
        systemctl enable bbt-os-tune.service >/dev/null 2>&1 || true
    fi
}

ensure_autostart() {
    # Only root can manage the system-wide login autostart entry.
    [ "$(id -u)" -eq 0 ] || return 0
    write_file "$AUTOSTART_FILE" "[Desktop Entry]
Type=Application
Name=BBT OS performance tuning
Comment=Apply session performance settings at login
Exec=/usr/local/bin/bbt-os-tune --user-only --quiet
Terminal=false
NoDisplay=true
OnlyShowIn=XFCE;
X-GNOME-Autostart-enabled=true
"
    chmod 644 "$AUTOSTART_FILE" 2>/dev/null || true
}

apply_system() {
    say "device profile: $profile (${cpus} vCPU, ${mem_mib} MiB RAM, vm=$is_vm, laptop=$is_laptop, software_render=$software_render)"
    apply_sysctl
    apply_cpu_governor
    apply_thp
    apply_io_scheduler
    ensure_service
}

# ---------------------------------------------------------------------------
# desktop tuning
# ---------------------------------------------------------------------------
apply_desktop() {
    if [ -z "$desktop_user" ]; then
        warn "no desktop user found; skipping session tuning"
        return 0
    fi
    ensure_autostart
    if ! has_desktop_session; then
        say "no active session for $desktop_user; settings will apply at next login via autostart"
        return 0
    fi
    if [ "$software_render" = 1 ] || [ "$is_vm" = 1 ] || [ "$is_lowmem" = 1 ]; then
        xfset xfwm4 /general/use_compositing bool false
        say "XFCE compositor disabled ($profile)"
    else
        say "hardware acceleration available; keeping XFCE compositor enabled"
    fi
    xfset xsettings /Gtk/CursorThemeName string Adwaita
    xfset xsettings /Gtk/CursorThemeSize int 24
    ok "XFCE session tuned for $desktop_user"
}

# ---------------------------------------------------------------------------
# revert
# ---------------------------------------------------------------------------
revert_all() {
    say "reverting BBT OS tuning"
    rm -f "$SYSCTL_FILE" "$UDEV_FILE" "$AUTOSTART_FILE"
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl disable --now bbt-os-tune.service >/dev/null 2>&1 || true
    fi
    rm -f "$SERVICE_FILE"
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    # restore a sane governor when available
    local gov_file avail
    for gov_file in /sys/devices/system/cpu/cpu*/cpufreq/scaling_available_governors; do
        [ -r "$gov_file" ] || continue
        avail=$(cat "$gov_file" 2>/dev/null || true)
        if [[ " $avail " == *" schedutil "* ]]; then
            echo schedutil >"${gov_file%scaling_available_governors}scaling_governor" 2>/dev/null || true
        elif [[ " $avail " == *" ondemand "* ]]; then
            echo ondemand >"${gov_file%scaling_available_governors}scaling_governor" 2>/dev/null || true
        fi
    done
    if has_desktop_session; then
        xfset xfwm4 /general/use_compositing bool true
    fi
    ok "BBT OS tuning removed (reboot/logout to fully restore defaults)"
}

# ---------------------------------------------------------------------------
# status
# ---------------------------------------------------------------------------
show_status() {
    local gov sched cur node
    echo "BBT OS tune status"
    echo "  profile: $profile"
    echo "  hardware: ${cpus} vCPU, ${mem_mib} MiB RAM, vm=$is_vm, laptop=$is_laptop, software_render=$software_render"
    gov=""
    for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -r "$f" ] && { gov=$(cat "$f" 2>/dev/null); break; }
    done
    echo "  cpu governor: ${gov:-n/a}"
    sched=""
    for dev in /sys/block/sd* /sys/block/vd* /sys/block/nvme*n*; do
        [ -r "$dev/queue/scheduler" ] || continue
        cur=$(cat "$dev/queue/scheduler" 2>/dev/null)
        cur=$(printf '%s' "$cur" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
        sched+="${dev##*/}=${cur:-unknown} "
    done
    echo "  i/o scheduler: ${sched:-n/a}"
    echo "  swappiness: $(cat /proc/sys/vm/swappiness 2>/dev/null || echo n/a)"
    echo "  vfs_cache_pressure: $(cat /proc/sys/vm/vfs_cache_pressure 2>/dev/null || echo n/a)"
    echo "  tcp congestion: $(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo n/a)"
    echo "  transparent hugepage: $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || echo n/a)"
    echo "  tune service file: $([ -f "$SERVICE_FILE" ] && echo present || echo absent)"
    echo "  autostart file: $([ -f "$AUTOSTART_FILE" ] && echo present || echo absent)"
    if has_desktop_session || [ "$(id -u)" -ne 0 ]; then
        local comp
        comp=$(xfconf-query -c xfwm4 -p /general/use_compositing 2>/dev/null || true)
        echo "  xfce compositing: ${comp:-unknown}"
    fi
}

case "$ACTION" in
    status) show_status ;;
    revert) revert_all ;;
    apply)
        case "$MODE" in
            boot) apply_system ;;
            user-only) apply_desktop ;;
            all) apply_system; apply_desktop ;;
        esac
        ;;
esac
