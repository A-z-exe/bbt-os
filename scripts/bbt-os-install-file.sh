#!/usr/bin/env bash
# BBT OS double-click installer.
#
# Handles .deb, .rpm, .AppImage, .run, .sh and generic executable installers
# opened from the file manager. Everything is GUI-driven (zenity + polkit) so
# no terminal window is needed; a text fallback is used when no display exists.
#
# Usage: bbt-os-install-file [--dry-run] <file>
set -uo pipefail

SELF="BBT OS installer"
FILE=""
DRY_RUN=0

for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --help|-h)
            printf 'Usage: bbt-os-install-file [--dry-run] <file>\n'
            printf 'Supported: .deb  .rpm  .AppImage  .run  .sh  executable\n'
            exit 0
            ;;
        *) FILE="$arg" ;;
    esac
done

if [ -z "$FILE" ]; then
    printf 'Usage: bbt-os-install-file [--dry-run] <file>\n' >&2
    exit 2
fi
if [ ! -f "$FILE" ]; then
    printf 'BBT OS installer: file not found: %s\n' "$FILE" >&2
    exit 1
fi
FILE="$(cd "$(dirname "$FILE")" && pwd)/$(basename "$FILE")"
name="${FILE##*/}"

gui=0
if [ -n "${DISPLAY:-}" ] && [ -z "${BBT_OS_NO_GUI:-}" ] && command -v zenity >/dev/null 2>&1; then
    gui=1
fi

markup() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

notify() {
    if [ "$gui" = 1 ]; then
        zenity --info --title="$SELF" --width=480 --text="$(markup "$1")" 2>/dev/null || true
    else
        printf '%s\n' "$1"
    fi
}

fail() {
    if [ "$gui" = 1 ]; then
        zenity --error --title="$SELF" --width=520 --text="$(markup "$1")" 2>/dev/null || true
    else
        printf 'ERROR: %s\n' "$1" >&2
    fi
    exit 1
}

ask() {
    if [ "$gui" = 1 ]; then
        zenity --question --title="$SELF" --width=480 \
            --ok-label="Continue" --cancel-label="Cancel" \
            --text="$(markup "$1")" 2>/dev/null
    else
        printf '%s [y/N] ' "$1"
        read -r answer || return 1
        case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
    fi
}

# Run a privileged command with polkit (graphical password prompt) and show a
# zenity pulse dialog while it works. Output is captured and shown on failure.
run_elevated() {
    local title="$1"; shift
    local log rcfile pid rc tailout
    if [ "$gui" != 1 ]; then
        "$@"
        return $?
    fi
    if ! command -v pkexec >/dev/null 2>&1; then
        fail "Cannot request administrator rights: pkexec (policykit-1) is not installed."
    fi
    log=$(mktemp "${TMPDIR:-/tmp}/bbt-os-install-XXXXXX.log") || {
        fail "Cannot create a temporary log file."
    }
    rcfile="${log%.log}.rc"
    ( "$@" >"$log" 2>&1; echo $? >"$rcfile" ) &
    pid=$!
    ( while kill -0 "$pid" 2>/dev/null; do printf '# %s\n' "$title"; sleep 0.4; done ) \
        | zenity --progress --pulsate --auto-close --no-cancel --width=420 \
                 --title="$SELF" --text="$title" >/dev/null 2>&1 || true
    wait "$pid" 2>/dev/null || true
    rc=$(cat "$rcfile" 2>/dev/null || echo 1)
    if [ "$rc" -ne 0 ]; then
        tailout=$(tail -n 25 "$log" 2>/dev/null || true)
        [ -n "$tailout" ] || tailout="No output was captured."
        zenity --error --title="$SELF" --width=600 \
            --text="$(markup "$title failed (exit $rc).

$tailout")" 2>/dev/null || true
    fi
    rm -f -- "$log" "$rcfile"
    return "$rc"
}

# Fallback for graphical sessions without zenity: run in an existing terminal.
run_in_terminal() {
    local title="$1" command="$2" runner
    runner=$(mktemp "${TMPDIR:-/tmp}/bbt-os-run-XXXXXX.sh") || fail "cannot create a temporary runner"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'set -uo pipefail\n'
        printf 'trap '\''rm -f -- "$0"'\'' EXIT\n'
        printf 'clear 2>/dev/null || true\n'
        printf 'echo %q\n' "$title"
        printf 'echo\n'
        printf '%s\n' "$command"
        printf 'rc=$?\n'
        printf 'echo\n'
        printf 'if [ "$rc" -eq 0 ]; then echo "Done."; else echo "Failed (exit $rc)."; fi\n'
        printf 'read -rp "Press Enter to close..." _\n'
    } >"$runner"
    chmod 700 "$runner"

    if command -v x-terminal-emulator >/dev/null 2>&1; then
        x-terminal-emulator -e "$runner" >/dev/null 2>&1 &
    elif command -v qterminal >/dev/null 2>&1; then
        qterminal -e "$runner" >/dev/null 2>&1 &
    elif command -v xfce4-terminal >/dev/null 2>&1; then
        xfce4-terminal -x "$runner" >/dev/null 2>&1 &
    elif command -v xterm >/dev/null 2>&1; then
        xterm -e "$runner" >/dev/null 2>&1 &
    else
        fail "No terminal emulator found. Install qterminal or xterm."
    fi
}

lower="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')"
case "$lower" in
    *.deb) kind=deb ;;
    *.rpm) kind=rpm ;;
    *.appimage) kind=appimage ;;
    *.run) kind=run ;;
    *.sh) kind=sh ;;
    *)
        mime="$(file -b --mime-type -- "$FILE" 2>/dev/null || true)"
        case "$mime" in
            application/x-executable|application/x-pie-executable) kind=run ;;
            application/x-shellscript) kind=sh ;;
            application/vnd.debian.binary-package) kind=deb ;;
            application/x-appimage) kind=appimage ;;
            *) fail "Unknown installer type: $name\nSupported: .deb, .rpm, .AppImage, .run, .sh and executables" ;;
        esac
        ;;
esac

if [ "$DRY_RUN" = 1 ]; then
    printf 'file: %s\ntype: %s\n' "$FILE" "$kind"
    case "$kind" in
        deb) printf 'command: pkexec apt-get install -y -- %q\n' "$FILE" ;;
        rpm) printf 'command: pkexec alien -i -- %q\n' "$FILE" ;;
        appimage) printf 'action: copy to ~/Applications, create wrapper and menu entry\n' ;;
        run) printf 'command: pkexec %q (GUI, no terminal)\n' "$FILE" ;;
        sh) printf 'command: pkexec bash %q (GUI, no terminal)\n' "$FILE" ;;
    esac
    exit 0
fi

# GUI without zenity but with a display: keep the old terminal flow working.
if [ "$gui" != 1 ] && [ -n "${DISPLAY:-}" ] && [ -z "${BBT_OS_NO_GUI:-}" ]; then
    use_terminal=1
else
    use_terminal=0
fi

case "$kind" in
    deb)
        dpkg-deb --info "$FILE" >/dev/null 2>&1 \
            || fail "$name is not a valid Debian package."
        ask "Install this Debian package?

$name

The administrator password will be requested." || exit 0
        if [ "$use_terminal" = 1 ]; then
            deb_cmd="$(printf 'sudo apt-get install -y -- %q' "$FILE")"
            run_in_terminal "BBT OS installer: $name" "$deb_cmd"
        elif [ "$gui" = 1 ]; then
            run_elevated "Installing $name" \
                pkexec env DEBIAN_FRONTEND=noninteractive apt-get install -y -- "$FILE" \
                || exit 1
            notify "Installed $name"
        else
            sudo apt-get install -y -- "$FILE" || exit 1
            notify "Installed $name"
        fi
        ;;

    rpm)
        ask "Install this RPM package?

$name

On Kali this is converted with alien; the administrator password will be requested." || exit 0
        if ! command -v alien >/dev/null 2>&1; then
            fail "RPM support requires alien. Install it first with: sudo apt install alien"
        fi
        if [ "$use_terminal" = 1 ]; then
            rpm_cmd="$(printf 'sudo alien -i -- %q' "$FILE")"
            run_in_terminal "BBT OS installer: $name" "$rpm_cmd"
        elif [ "$gui" = 1 ]; then
            run_elevated "Installing $name" \
                pkexec env DEBIAN_FRONTEND=noninteractive alien -i -- "$FILE" \
                || exit 1
            notify "Installed $name"
        else
            sudo alien -i -- "$FILE" || exit 1
            notify "Installed $name"
        fi
        ;;

    appimage)
        head -c 4 -- "$FILE" | grep -q $'\x7fELF' \
            || fail "$name does not look like an AppImage (missing ELF header)."
        dest="$HOME/Applications/$name"
        if [ -e "$dest" ]; then
            ask "An AppImage with this name already exists:

$dest

Replace it?" || exit 0
        fi
        ask "Install this AppImage into your applications folder?

$name

It will be copied to ~/Applications and added to the menu." || exit 0

        mkdir -p "$HOME/Applications" "$HOME/.local/bin" "$HOME/.local/share/applications"
        cp -f -- "$FILE" "$dest" || fail "Could not copy the AppImage."
        chmod +x -- "$dest"

        slug="$(printf '%s' "${name%.*}" | sed 's/[^A-Za-z0-9._-]/-/g')"
        wrapper="$HOME/.local/bin/bbt-os-$slug"
        {
            printf '#!/usr/bin/env bash\n'
            printf '# Generated by BBT OS installer.\n'
            printf 'APPIMAGE_EXTRACT_AND_RUN=1 exec %q "$@"\n' "$dest"
        } >"$wrapper"
        chmod 700 "$wrapper"

        {
            printf '[Desktop Entry]\n'
            printf 'Type=Application\n'
            printf 'Name=%s\n' "${name%.*}"
            printf 'Comment=Installed by BBT OS installer\n'
            printf 'Exec=%s %%U\n' "$wrapper"
            printf 'Icon=application-x-executable\n'
            printf 'Terminal=false\n'
            printf 'Categories=Utility;\n'
        } >"$HOME/.local/share/applications/bbt-os-$slug.desktop"

        update-desktop-database "$HOME/.local/share/applications" >/dev/null 2>&1 || true
        notify "Installed $name

Location: $dest
Menu entry: bbt-os-$slug
The wrapper uses extract-and-run, so it works without libfuse2."
        ;;

    run|sh)
        # Shell/self-extracting installers need root for system installs, but
        # some only install into the user's home. Let the user pick in the GUI.
        as_admin=1
        if [ "$gui" = 1 ]; then
            choice=$(zenity --list --radiolist --title="$SELF" --width=540 --height=270 \
                --text="How should \"$name\" be run?

Choose Administrator for normal system installers (asks for password)." \
                --hide-header --print-column=2 --column="" --column="Mode" --column="Description" \
                TRUE "Administrator" "System-wide install (recommended)" \
                FALSE "Current user" "Install only for $USER, no password" 2>/dev/null) || exit 0
            case "$choice" in
                "Current user") as_admin=0 ;;
                "Administrator") as_admin=1 ;;
                *) exit 0 ;;
            esac
        else
            ask "Run this installer script as administrator (root)?

$name

Only continue if you trust this file." || as_admin=0
        fi

        if [ "$as_admin" = 1 ]; then
            ask "Run this installer as administrator?

$name

The administrator password will be requested." || exit 0
            if [ "$kind" = sh ]; then
                if [ "$use_terminal" = 1 ]; then
                    run_in_terminal "BBT OS installer: $name" "sudo bash $(printf '%q' "$FILE")"
                elif [ "$gui" = 1 ]; then
                    run_elevated "Running $name" pkexec bash "$FILE" || exit 1
                    notify "Finished running $name"
                else
                    sudo bash "$FILE" || exit 1
                    notify "Finished running $name"
                fi
            else
                chmod +x -- "$FILE" 2>/dev/null || true
                if [ "$use_terminal" = 1 ]; then
                    run_in_terminal "BBT OS installer: $name" "sudo $(printf '%q' "$FILE")"
                elif [ "$gui" = 1 ]; then
                    run_elevated "Running $name" pkexec "$FILE" || exit 1
                    notify "Finished running $name"
                else
                    sudo "$FILE" || exit 1
                    notify "Finished running $name"
                fi
            fi
        else
            if [ "$kind" = sh ]; then
                if [ "$use_terminal" = 1 ]; then
                    run_in_terminal "BBT OS installer: $name" "bash $(printf '%q' "$FILE")"
                elif [ "$gui" = 1 ]; then
                    ask "Run this installer as your user?

$name

Only continue if you trust this file." || exit 0
                    run_elevated "Running $name" bash "$FILE" || exit 1
                    notify "Finished running $name"
                else
                    bash "$FILE" || exit 1
                    notify "Finished running $name"
                fi
            else
                chmod +x -- "$FILE" 2>/dev/null || true
                if [ "$use_terminal" = 1 ]; then
                    run_in_terminal "BBT OS installer: $name" "$(printf '%q' "$FILE")"
                elif [ "$gui" = 1 ]; then
                    ask "Run this installer as your user?

$name

Only continue if you trust this file." || exit 0
                    run_elevated "Running $name" "$FILE" || exit 1
                    notify "Finished running $name"
                else
                    "$FILE" || exit 1
                    notify "Finished running $name"
                fi
            fi
        fi
        ;;
esac
