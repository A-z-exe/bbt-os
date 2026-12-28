#!/usr/bin/env bash
# Automatic performance tuning for BBT OS (runs during install and refresh).

install_performance() {
    step "Performance tuning"
    install -m 755 "$HERE/scripts/bbt-os-tune.sh" /usr/local/bin/bbt-os-tune
    # System side: sysctl, governor, I/O scheduler, boot service.
    if /usr/local/bin/bbt-os-tune --boot --quiet; then
        ok "system tuning applied (sysctl, CPU governor, I/O scheduler, THP)"
    else
        warn "some system tuning steps reported errors; see 'bbt-os-tune --status'"
    fi
    # Desktop side: applied immediately when a session is active and persisted
    # through /etc/xdg/autostart/bbt-os-tune.desktop for the next login.
    if [ -n "${TARGET_USER:-}" ] && [ "$TARGET_USER" != "root" ]; then
        /usr/local/bin/bbt-os-tune --user-only --quiet --target-user "$TARGET_USER" || true
        ok "desktop tuning ready for $TARGET_USER (bbt-os-tune)"
    fi
    ok "run 'bbt-os-tune --status' to inspect, or 'sudo bbt-os-tune --revert' to undo"
}
