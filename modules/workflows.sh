#!/usr/bin/env bash
# BBT OS matched workflows: web, WordPress, Android and AD chains.

install_workflows() {
    step "Matched workflows"
    install -m 755 "$HERE/scripts/bbt-workflow.sh" /usr/local/bin/bbt-workflow
    install -m 755 "$HERE/scripts/bbt-surface.sh" /usr/local/bin/bbt-surface
    install -m 755 "$HERE/scripts/bbt-bounty.sh" /usr/local/bin/bbt-bounty
    install -m 755 "$HERE/scripts/bbt-access.sh" /usr/local/bin/bbt-access
    install -m 755 "$HERE/scripts/bbt-audit.sh" /usr/local/bin/bbt-audit
    install -m 755 "$HERE/scripts/bbt-credtest.sh" /usr/local/bin/bbt-credtest
    install -m 755 "$HERE/scripts/bbt-auto.sh" /usr/local/bin/bbt-auto
    install -d /opt/bbt-os/scripts
    install -m 755 "$HERE/scripts/bbt-auto-report.py" /opt/bbt-os/scripts/bbt-auto-report.py
    install -m 755 "$HERE/scripts/bbt-auto-iot.py" /opt/bbt-os/scripts/bbt-auto-iot.py
    install -m 755 "$HERE/scripts/bbt-intel.py" /opt/bbt-os/scripts/bbt-intel.py
    install -m 755 "$HERE/scripts/bbt-intel.py" /usr/local/bin/bbt-intel
    install -m 755 "$HERE/scripts/bbt-exploit.sh" /opt/bbt-os/scripts/bbt-exploit.sh
    install -d -o "$TARGET_USER" -g "$TARGET_GROUP" "$TARGET_HOME/bbt/runs" "$TARGET_HOME/bbt/bounty"
    ok "bbt-workflow ready: web, wordpress, android and ad recipes"
    ok "bbt-surface ready: scope-gated headers, discovery and JS bundle audit"
    ok "bbt-bounty ready: programs, report gate and income ledger"
    ok "bbt-access ready: password-protected web terminal with a public link"
    ok "bbt-audit ready: passive web security audit for authorized targets"
    ok "bbt-credtest ready: scope-gated web login form password test (hydra + Tor/proxy)"
    ok "bbt-auto ready: autonomous web/network/IoT/system/APK attack chains with unified report"
    ok "bbt-intel ready: Exploit-DB RSS + CISA KEV intelligence for bbt-auto fingerprint matching"
}
