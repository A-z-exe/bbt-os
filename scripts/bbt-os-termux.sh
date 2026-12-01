#!/usr/bin/env bash
# BBT OS on Android — Termux + proot-distro Kali installer.
#
# Turns a stock Termux install into a BBT OS bug-bounty workstation by running
# the real Kali userland under proot (no root, no custom recovery needed) and
# applying the BBT OS overlay headlessly inside it.
#
# Usage (inside Termux):
#   bash scripts/bbt-os-termux.sh            # full headless install
#   bash scripts/bbt-os-termux.sh --no-web   # skip the web/recon tool group
#   bash scripts/bbt-os-termux.sh --web-only # web tooling only
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
DISTRO="kali"
ROOTFS="${PREFIX:-/data/data/com.termux/files/usr}/var/lib/proot-distro/installed-rootfs/$DISTRO"

err()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; }
log()  { printf '\033[1;32m[*]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
ok()   { printf '    \033[32mOK\033[0m %s\n' "$*"; }

# --- 1. must be running under Termux ---------------------------------------
case "${PREFIX:-}" in
    *com.termux*) : ;;
    *)
        err "This installer must run inside Termux on Android."
        err "Install Termux (F-Droid build), open it, then:"
        err "  pkg install -y git"
        err "  git clone https://github.com/A-z-exe/bbt-os.git"
        err "  bash bbt-os/scripts/bbt-os-termux.sh"
        exit 1 ;;
esac

# --- 2. Termux prerequisites ----------------------------------------------
log "Installing Termux prerequisites (proot-distro, curl, git, tar)"
pkg update -y >/dev/null 2>&1 || warn "pkg update reported issues; continuing"
if ! pkg install -y proot-distro curl git tar; then
    err "could not install prerequisites; check your network and retry"
    exit 1
fi

# --- 3. Kali rootfs under proot -------------------------------------------
if [ -d "$ROOTFS" ]; then
    ok "Kali rootfs already present"
else
    log "Installing Kali rootfs under proot (one-time, ~1-2 GB download)"
    if ! proot-distro install "$DISTRO"; then
        err "proot-distro install $DISTRO failed"
        exit 1
    fi
fi

# --- 4. copy this checkout into the rootfs --------------------------------
log "Staging BBT OS into the Kali rootfs at /root/bbt-os"
rm -rf "$ROOTFS/root/bbt-os"
mkdir -p "$ROOTFS/root"
cp -a "$REPO_ROOT" "$ROOTFS/root/bbt-os"
rm -rf "$ROOTFS/root/bbt-os/.git"

# --- 5. headless provision inside proot -----------------------------------
log "Running the BBT OS headless provision inside Kali (this takes a while)"
log "Extra args: $*"
if ! proot-distro login "$DISTRO" -- bash /root/bbt-os/provision.sh --headless "$@"; then
    err "provisioning reported errors; re-run to resume (apt is idempotent)"
    exit 1
fi

# --- 6. Termux-side convenience launchers ---------------------------------
log "Installing Termux launchers (bbt, bbt-shell)"
cat > "$PREFIX/bin/bbt" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
exec proot-distro login $DISTRO -- bbt "\$@"
EOF
cat > "$PREFIX/bin/bbt-shell" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
exec proot-distro login $DISTRO -- bash
EOF
chmod +x "$PREFIX/bin/bbt" "$PREFIX/bin/bbt-shell"
ok "bbt, bbt-shell"

cat <<EOF

=== BBT OS on Android is ready ===
  bbt --help        run the toolkit inside Kali
  bbt-shell         open a root shell in the Kali userland
  bbt-os-doctor     health check (inside: bbt-shell, then bbt-os-doctor)

Storage: the Kali rootfs lives under
  $ROOTFS
Re-run this script any time to update; apt layers are idempotent.
EOF