#!/usr/bin/env bash
# bbt-auto - autonomous, scope-gated attack chain for BBT OS.
#
# One command that detects what the target is and runs the right chain:
#   web      website / domain / URL      recon -> vuln scan -> PoC verify -> report
#   network  IP / internal CIDR / AD     host discovery -> nmap -> web/AD/IoT checks
#   iot      smart-home / cameras / ICS  nmap -> web/LuCI/ONVIF/MQTT/RTSP/Modbus probes
#   system   this machine / a host audit SUID, sudo, docker, caps, listeners, SSH
#   android  APK file                    apktool -> jadx -> endpoints/secrets
#
# Every finding is written to findings.tsv and turned into report/report.md.
# Authorized targets only. Web/network targets MUST be inside the scope file.
#
# Examples:
#   bbt-auto --target https://app.example.com --scope ~/scope.txt --authorized
#   bbt-auto --target 192.168.1.0/24 --scope ~/scope.txt --authorized --deep
#   bbt-auto --target 192.168.1.50 --scope ~/scope.txt --authorized
#   bbt-auto --target local --authorized
#   bbt-auto --target app.apk --authorized
set -uo pipefail

VERSION="$(cat /usr/share/bbt-os/VERSION 2>/dev/null || echo dev)"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
USER_HOME="${HOME:-/root}"
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
    USER_HOME="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
fi
RUNS="$USER_HOME/bbt/runs"

RED=$'\033[31m'; GREEN=$'\033[32m'; AMBER=$'\033[33m'; CYAN=$'\033[36m'; BOLD=$'\033[1m'; OFF=$'\033[0m'
[ -t 1 ] || { RED=""; GREEN=""; AMBER=""; CYAN=""; BOLD=""; OFF=""; }
info() { printf '%s[*]%s %s\n' "$GREEN" "$OFF" "$*"; }
warn() { printf '%s[!]%s %s\n' "$AMBER" "$OFF" "$*"; }
die()  { printf '%s[x]%s %s\n' "$RED" "$OFF" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

usage() {
    cat <<'EOF'
Usage: bbt-auto --target TARGET [options]

  --target, -t TARGET   URL, domain, IP, CIDR, .apk file, or "local"/"system"
  --scope, -s FILE      Authorized scope file (one host/domain/URL/CIDR per line).
                        Required for web and network targets.
  --authorized          Confirm you have written permission to test the target
                        (otherwise you must type AUTHORIZED interactively).
  --mode, -m MODE       auto (default) | web | network | iot | system | android
  --out, -o DIR         Run directory (default: ~/bbt/runs/auto-<target>-<time>)
  --deep                Deeper scans: katana crawl, ffuf, commix, nikto, full corpus
  --quick               Skip slower fuzzing stages
  --rate N              Requests per second for web tools (default 20)
  --allow-private       Allow private/loopback targets in the BBT engine
  --no-bbt              Skip the BugBountyToolkit engine (-m auto) stage
  --no-intel            Skip Exploit-DB / CISA KEV fingerprint correlation
                        (enabled by default, syncs the intel cache when stale)
  --dry-run             Print the plan without touching the target
  -h, --help            Show this help

Outputs: <run>/report/report.md, <run>/report/findings.json, <run>/findings.tsv,
         raw tool output under recon/, scan/, audit/, engine/, exploit/evidence/.

Only run against systems you own or have explicit written permission to test.
EOF
}

TARGET=""; SCOPE=""; OUT=""; MODE="auto"; AUTHORIZED=0
DEEP=0; QUICK=0; RATE=20; TIMEOUT=15; ALLOW_PRIVATE=0; USE_BBT=1; USE_INTEL=1; DRY=0

while [ $# -gt 0 ]; do
    case "$1" in
        -t|--target) TARGET=${2:-}; shift 2 ;;
        --target=*) TARGET=${1#*=}; shift ;;
        -s|--scope) SCOPE=${2:-}; shift 2 ;;
        --scope=*) SCOPE=${1#*=}; shift ;;
        -o|--out) OUT=${2:-}; shift 2 ;;
        --out=*) OUT=${1#*=}; shift ;;
        -m|--mode) MODE=${2:-}; shift 2 ;;
        --mode=*) MODE=${1#*=}; shift ;;
        --authorized) AUTHORIZED=1; shift ;;
        --deep) DEEP=1; shift ;;
        --quick) QUICK=1; shift ;;
        --rate) RATE=${2:-20}; shift 2 ;;
        --rate=*) RATE=${1#*=}; shift ;;
        --timeout) TIMEOUT=${2:-15}; shift 2 ;;
        --timeout=*) TIMEOUT=${1#*=}; shift ;;
        --allow-private) ALLOW_PRIVATE=1; shift ;;
        --no-bbt) USE_BBT=0; shift ;;
        --no-intel) USE_INTEL=0; shift ;;
        --dry-run) DRY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
done

[ -n "$TARGET" ] || { usage >&2; exit 2; }
[ -f "$SCOPE" ] || [ -z "$SCOPE" ] || die "scope file not found: $SCOPE"

# ---------------------------------------------------------------------------
# locate companion scripts
# ---------------------------------------------------------------------------
find_script() {
    local name=$1 p
    for p in "$SCRIPT_DIR/$name" "/opt/bbt-os/scripts/$name" "/usr/share/bbt-os/scripts/$name"; do
        [ -f "$p" ] && { printf '%s' "$p"; return 0; }
    done
    return 1
}
EXPLOIT_SCRIPT="$(find_script bbt-exploit.sh || true)"
REPORT_SCRIPT="$(find_script bbt-auto-report.py || true)"
IOT_SCRIPT="$(find_script bbt-auto-iot.py || true)"
INTEL_SCRIPT="$(find_script bbt-intel.py || true)"

# ---------------------------------------------------------------------------
# scope helpers
# ---------------------------------------------------------------------------
scope_allows() {
    # scope_allows <target> <scope-file>
    python3 - "$1" "$2" <<'PY'
import ipaddress, socket, sys
from urllib.parse import urlparse

raw, scope_file = sys.argv[1], sys.argv[2]
local_names = {"local", "system", "self", "host", "localhost", "127.0.0.1", "::1"}
hostname = socket.gethostname().lower()
fqdn = ""
try:
    fqdn = socket.getfqdn().lower()
except Exception:
    pass

def parse_target(value):
    v = value.strip()
    if not v:
        return None
    low = v.lower()
    if low in local_names or low == hostname or (fqdn and low == fqdn):
        return ("local", None, "/")
    if "://" in v:
        u = urlparse(v)
        host = (u.hostname or "").lower().rstrip(".")
        return ("url", host, u.path or "/")
    v = v.split("#", 1)[0].strip()
    if "/" in v and not v.startswith("/"):
        head, tail = v.split("/", 1)
        try:
            net = ipaddress.ip_network(v, strict=False)
            return ("cidr", net, "/")
        except ValueError:
            pass
        try:
            ip = ipaddress.ip_address(head.split(":")[0] if head.count(":") == 1 and "." in head else head.strip("[]"))
            # IPv6 with port is ambiguous; only treat as host:port for IPv4.
            if "." in head:
                return ("url", str(ip), "/" + tail)
        except ValueError:
            pass
        host = head.split(":", 1)[0].lower().rstrip(".")
        return ("url", host, "/" + tail)
    # bare IPv6 in brackets or plain
    try:
        if v.startswith("[") and "]" in v:
            rest = v[v.index("]") + 1:]
            ip = ipaddress.ip_address(v[1:v.index("]")])
            port = rest[1:] if rest.startswith(":") else ""
            return ("url", str(ip), "/") if port else ("ip", ip, "/")
        return ("ip", ipaddress.ip_address(v), "/")
    except ValueError:
        pass
    if ":" in v:
        head, port = v.rsplit(":", 1)
        if port.isdigit():
            v = head
    return ("host", v.lower().rstrip("."), "/")

t = parse_target(raw)
if t is None:
    sys.exit(1)
tkind, thost, tpath = t

def clean(line):
    line = line.split("#", 1)[0].strip()
    return line

def allows(entry):
    e = clean(entry)
    if not e:
        return False
    low = e.lower()
    if low in {"local", "system", "self", "host", "localhost", "127.0.0.1", "::1"} or low == hostname or (fqdn and low == fqdn):
        if tkind == "local":
            return True
        if tkind == "ip" and str(thost) in {"127.0.0.1", "::1"}:
            return True
        if tkind == "url" and thost in {"localhost", "127.0.0.1", "::1", hostname, fqdn}:
            return True
        return False
    if "://" in e:
        u = urlparse(e)
        eh = (u.hostname or "").lower().rstrip(".")
        epath = u.path or "/"
        if epath != "/":
            if tkind not in ("url",):
                return False
            if not (tpath == epath or tpath.startswith(epath.rstrip("/") + "/")):
                return False
        return host_matches_hostname(eh)
    # CIDR
    if "/" in e:
        try:
            net = ipaddress.ip_network(e, strict=False)
        except ValueError:
            return False
        if tkind == "cidr":
            return thost.subnet_of(net) or thost == net
        if tkind == "ip":
            return thost in net
        return False
    # exact IP
    try:
        ip = ipaddress.ip_address(e)
        return tkind == "ip" and thost == ip
    except ValueError:
        pass
    # domain / wildcard
    if e.startswith("*."):
        suffix = e[1:].lower()
        if tkind in ("url", "host"):
            return thost.endswith(suffix) and thost != suffix[1:]
        return False
    return host_matches_hostname(e)

def host_matches_hostname(eh):
    eh = eh.lower().rstrip(".")
    if eh.startswith("*."):
        suffix = eh[1:]
        return tkind in ("url", "host") and thost.endswith(suffix) and thost != suffix[1:]
    if tkind in ("url", "host"):
        return thost == eh or thost.endswith("." + eh)
    if tkind == "local":
        return eh in {"local", "system", "localhost", "127.0.0.1", "::1", hostname, fqdn}
    return False

try:
    with open(scope_file, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if allows(line):
                sys.exit(0)
except OSError:
    sys.exit(2)
sys.exit(1)
PY
}

auth_gate() {
    [ "$AUTHORIZED" = 1 ] && return 0
    printf '%s[!]%s Authorized targets only. Type AUTHORIZED to continue: ' "$AMBER" "$OFF"
    local answer; read -r answer
    [ "$answer" = "AUTHORIZED" ] || die "aborted"
}

# ---------------------------------------------------------------------------
# target classification
# ---------------------------------------------------------------------------
is_ip() {
    python3 -c 'import ipaddress,sys
try: ipaddress.ip_address(sys.argv[1]); sys.exit(0)
except ValueError: sys.exit(1)' "$1" 2>/dev/null
}
is_cidr() {
    python3 -c 'import ipaddress,sys
try: ipaddress.ip_network(sys.argv[1], strict=False); sys.exit(0)
except ValueError: sys.exit(1)' "$1" 2>/dev/null
}
detect_mode() {
    case "$TARGET" in
        local|system|self|host) printf 'system' ;;
        *.apk|*.APK) printf 'android' ;;
        http://*|https://*) printf 'web' ;;
        */*) if is_cidr "$TARGET"; then printf 'network'; else printf 'web'; fi ;;
        *)
            if is_ip "$TARGET"; then
                case "$TARGET" in 127.0.0.1|::1) printf 'system' ;; *) printf 'network' ;; esac
            elif [ "$TARGET" = "$(hostname 2>/dev/null)" ] || [ "$TARGET" = "$(hostname -f 2>/dev/null)" ]; then
                printf 'system'
            else
                printf 'web'
            fi ;;
    esac
}

[ "$MODE" = auto ] && MODE="$(detect_mode)"
case "$MODE" in web|network|iot|system|android) ;; *) die "unsupported mode: $MODE" ;; esac

# Scope gate
if [ "$MODE" = system ]; then
    if [ -n "$SCOPE" ]; then
        scope_allows local "$SCOPE" || scope_allows "$TARGET" "$SCOPE" \
            || die "$TARGET is NOT inside $SCOPE (add 'local' to the scope file for host audits)"
    fi
    if [ "$MODE" = system ] && [ "$TARGET" != local ] && ! is_ip "$TARGET"; then
        warn "system mode audits the local machine; ignoring remote target '$TARGET'"
    fi
    TARGET="local"
elif [ "$MODE" = android ]; then
    [ -f "$TARGET" ] || die "APK not found: $TARGET"
else
    [ -n "$SCOPE" ] || die "--scope is required for $MODE targets"
    scope_allows "$TARGET" "$SCOPE" || die "$TARGET is NOT inside $SCOPE"
fi
auth_gate

# ---------------------------------------------------------------------------
# run directory + findings store
# ---------------------------------------------------------------------------
slug() { printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-60; }
mkdir -p "$RUNS" 2>/dev/null || true
if [ -z "$OUT" ]; then
    STAMP="$(date +%Y%m%d-%H%M%S)"
    if [ "$MODE" = system ]; then
        OUT="$RUNS/auto-system-$(slug "$(hostname)")-$STAMP"
    else
        OUT="$RUNS/auto-$MODE-$(slug "$TARGET")-$STAMP"
    fi
fi
mkdir -p "$OUT"/{recon,scan,exploit,report,agent}
if [ "$MODE" = iot ]; then mkdir -p "$OUT/scan/iot"; fi
FINDINGS_FILE="$OUT/findings.tsv"
SEEN_FILE="$OUT/.findings-seen"
AGENT_LOG="$OUT/agent/run.log"
: >"$FINDINGS_FILE"; : >"$SEEN_FILE"; : >"$AGENT_LOG"
FINDING_COUNT=0

add_finding() {
    # class target title severity status evidence [remediation]
    local cls=$1 f_target=$2 title=$3 sev=$4 status=$5 evidence=$6 remediation=${7:-}
    [ -n "$title" ] || return 0
    local clean_target clean_title clean_ev clean_rem key
    clean_target=$(printf '%s' "$f_target" | tr '\t\n\r' '   ')
    clean_title=$(printf '%s' "$title" | tr '\t\n\r' '   ')
    clean_ev=$(printf '%s' "$evidence" | tr '\t\n\r' '   ')
    clean_rem=$(printf '%s' "$remediation" | tr '\t\n\r' '   ')
    key="${cls}|${clean_title}|${clean_target}"
    if grep -qxF -- "$key" "$SEEN_FILE" 2>/dev/null; then
        return 0
    fi
    printf '%s\n' "$key" >>"$SEEN_FILE"
    FINDING_COUNT=$((FINDING_COUNT + 1))
    printf 'F%03d\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$FINDING_COUNT" "$cls" "$clean_target" "$clean_title" \
        "$(printf '%s' "$sev" | tr 'A-Z' 'a-z')" "$status" "$clean_ev" "$clean_rem" >>"$FINDINGS_FILE"
}

log() { info "$*"; printf '[*] %s\n' "$*" >>"$AGENT_LOG"; }

run_limit() {
    # run_limit <seconds> <description> <command...>
    local secs=$1 desc=$2; shift 2
    if [ "$DRY" = 1 ]; then
        log "[dry-run] $desc"
        printf '    %s\n' "$*" >>"$AGENT_LOG"
        return 0
    fi
    log "$desc"
    if [ "$secs" -gt 0 ] 2>/dev/null; then
        timeout "$secs" "$@" >>"$AGENT_LOG" 2>&1
    else
        "$@" >>"$AGENT_LOG" 2>&1
    fi
    local rc=$?
    [ "$rc" -eq 0 ] || warn "step failed or timed out (rc=$rc): $desc"
    return 0
}

# ---------------------------------------------------------------------------
# finding importers (nuclei / audit / exploit evidence / engine)
# ---------------------------------------------------------------------------
import_nuclei() {
    local file=$1 cls=$2 label=${3:-Nuclei}
    [ -s "$file" ] || return 0
    local rel=${file#"$OUT"/}
    while IFS=$'\t' read -r sev title url; do
        [ -n "$title" ] || continue
        add_finding "$cls" "${url:-$TARGET}" "$label: $title" "${sev:-info}" "UNCONFIRMED" \
            "matched at $url (see $rel)" \
            "Review the template evidence, confirm manually and apply the vendor fix or hardening."
    done < <(python3 - "$file" <<'PY'
import json, re, sys
sevs = {"critical", "high", "medium", "low", "info"}
seen = set()
for raw in open(sys.argv[1], encoding="utf-8", errors="replace"):
    line = raw.strip()
    if not line:
        continue
    sev, title, url = "", "", ""
    if line.startswith("{"):
        try:
            d = json.loads(line)
            info = d.get("info") or {}
            sev = str(info.get("severity") or "info").lower()
            title = str(d.get("template-id") or info.get("name") or "finding")
            url = str(d.get("matched-at") or d.get("host") or "")
        except Exception:
            continue
    elif line.startswith("## "):
        parts = line.split(None, 2)
        if len(parts) >= 3:
            url, title = parts[1], parts[2]
            sev = "info"
    elif "|" in line and not line.startswith("["):
        a, b = line.split("|", 1)
        url, title, sev = a.strip(), b.strip(), "info"
    else:
        toks = re.findall(r"\[([^\]]*)\]", line)
        rest = re.sub(r"^(\[[^\]]*\]\s*)+", "", line).split()
        url = rest[0] if rest else ""
        sev = next((t.lower() for t in toks if t.lower() in sevs), "info")
        title = toks[0] if toks else line[:80]
        if len(toks) >= 3 and toks[1].lower() in {"http", "https", "tcp", "udp", "ssl", "dns", "network", "javascript", "headless", "file", "code", "websocket", "whois"}:
            title = toks[0]
    if not title:
        continue
    key = (title, url)
    if key in seen:
        continue
    seen.add(key)
    clean = lambda s: str(s).replace("\t", " ").replace("\n", " ")[:300]
    print("\t".join(clean(x) for x in (sev or "info", title, url)))
PY
    )
}

import_audit() {
    local rundir
    for rundir in "$OUT"/audit/audit-*; do
        [ -f "$rundir/summary.tsv" ] || continue
        local rel=${rundir#"$OUT"/}
        while IFS=$'\t' read -r typ key status detail; do
            case "$status" in fail|warn) ;; *) continue ;; esac
            local sev=low; [ "$status" = fail ] && sev=medium
            add_finding web "$TARGET" "Web audit: $typ / $key" "$sev" "UNCONFIRMED" \
                "${detail:-no detail} (see $rel/summary.tsv)" \
                "Fix the reported header/TLS/cookie/path issue and re-run bbt-audit."
        done <"$rundir/summary.tsv"
    done
}

import_surface() {
    local f line rel sev status
    for f in "$OUT"/surface/bbt/runs/surface-*/findings.txt; do
        [ -f "$f" ] || continue
        rel=${f#"$OUT"/}
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            case "$line" in
                exposed-artifact:*)
                    local asev=medium
                    case "$line" in
                        */.env*|*/.git*|*/.DS_Store*|*backup*|*.sql*|*.zip*|*.bak*|*.kdbx*|*secret*|*actuator/env*) asev=high ;;
                        *) asev=medium ;;
                    esac
                    add_finding web "$TARGET" "Surface: exposed artifact${line#exposed-artifact:}" "$asev" CONFIRMED \
                        "$line (see $rel)" \
                        "Remove the exposed file from the web root and rotate any credentials it contains." ;;
                secret-candidate:*)
                    add_finding web "$TARGET" "Surface: secret candidate in JS bundle" high UNCONFIRMED \
                        "$line (see $rel)" \
                        "Verify whether the key is live, revoke/rotate it and remove secrets from client bundles." ;;
                exposed-source-map:*)
                    add_finding web "$TARGET" "Surface: exposed source map${line#exposed-source-map:}" medium UNCONFIRMED \
                        "$line (see $rel)" \
                        "Stop publishing .map files to production or restrict access to them." ;;
                redirect-left-scope:*)
                    add_finding web "$TARGET" "Surface: redirect leaves scope" low UNCONFIRMED \
                        "$line (see $rel)" \
                        "Review the redirect target; open redirects can be used in phishing and OAuth flows." ;;
                *) : ;;  # missing-header / soft-404 are covered by bbt-audit or informational
            esac
        done <"$f"
    done
}

import_exploit_evidence() {
    local evdir rel status details vuln
    for evdir in "$OUT"/exploit/evidence/*/; do
        [ -d "$evdir" ] || continue
        [ -f "$evdir/verification.txt" ] || continue
        status=$(head -n1 "$evdir/verification.txt" 2>/dev/null | tr -d '\r')
        rel=${evdir#"$OUT"/}
        vuln=$(basename "$evdir")
        details=$(head -n 3 "$evdir/poc-details.txt" 2>/dev/null | tr '\n' ' ')
        case "$status" in
            CONFIRMED)
                add_finding web "$TARGET" "Confirmed PoC: $vuln" "high" "CONFIRMED" \
                    "${details:-verification.txt=CONFIRMED} (evidence: $rel)" \
                    "Remediate the confirmed vulnerability, rotate any exposed secrets and re-verify with bbt-exploit." ;;
            INFO)
                # Templates emit INFO when a request merely completed (e.g. the
                # generic capture on a Nikto observation). That is evidence, not
                # a finding; it stays under exploit/evidence but not in findings.tsv.
                : ;;
            UNCONFIRMED|*)
                add_finding web "$TARGET" "PoC not confirmed: $vuln" "low" "UNCONFIRMED" \
                    "${details:-verification.txt=$status} (evidence: $rel)" \
                    "Reproduce manually; only report after confirming impact." ;;
        esac
    done
}

import_engine_findings() {
    local summaries=() path
    mapfile -t summaries < <(find "$OUT/engine" -name scan_summary.json -type f 2>/dev/null)
    [ "${#summaries[@]}" -gt 0 ] || return 0
    while IFS=$'\x1f' read -r sev title ftarget cat evidence remediation path; do
        [ -n "$title" ] || continue
        add_finding "${MODE:-web}" "${ftarget:-$TARGET}" "BBT engine: $title" "${sev:-info}" "UNCONFIRMED" \
            "${evidence:-$cat} (see ${path#"$OUT"/})" "${remediation:-Review and remediate the reported issue.}"
    done < <(python3 - "${summaries[@]}" <<'PY'
import hashlib, json, random, re, ssl, sys, urllib.parse, urllib.request

CTX = ssl._create_unverified_context()
UA = "Mozilla/5.0 bbt-auto/soft404-filter"
_cache = {}


def fetch(url):
    try:
        req = urllib.request.Request(url, headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=5, context=CTX) as resp:
            data = resp.read(300000)
            return resp.status, hashlib.sha256(data).hexdigest()
    except Exception:
        return None, None


def soft404(url, origin):
    pu, po = urllib.parse.urlsplit(url), urllib.parse.urlsplit(origin)
    if pu.scheme not in ("http", "https") or pu.netloc.lower() != po.netloc.lower():
        return False
    base_origin = f"{pu.scheme}://{pu.netloc}"
    if base_origin not in _cache:
        bcode, bhash = fetch(f"{base_origin}/.bbt-nonexistent-{random.randint(100000, 999999)}")
        _cache[base_origin] = (bcode, bhash)
    bcode, bhash = _cache[base_origin]
    if bcode != 200 or not bhash:
        return False
    code, h = fetch(url)
    return code == 200 and h == bhash


def candidate_urls(finding):
    target = str(finding.get("target") or "")
    evidence = str(finding.get("evidence") or "")
    urls = []
    tp = urllib.parse.urlsplit(target) if "://" in target else None
    if tp and tp.path not in ("", "/"):
        urls.append(target)
    urls += re.findall(r"https?://[^\s)\"']+", evidence)
    seen, out = set(), []
    for u in urls:
        u = u.rstrip(".,;")
        if u not in seen:
            seen.add(u)
            out.append(u)
    return out


def filter_evidence(finding):
    target = str(finding.get("target") or "")
    evidence = str(finding.get("evidence") or "")
    category = str(finding.get("category") or "")
    if category not in ("endpoint-discovery", "content-discovery"):
        return evidence, 0, 0
    if not re.search(r"https?://", evidence):
        return evidence, 0, 0
    keep, checked = set(), 0
    for u in candidate_urls(finding):
        if checked >= 12:
            break
        checked += 1
        if not soft404(u, target):
            keep.add(u)
    new_lines = []
    for ln in evidence.splitlines():
        ln_urls = re.findall(r"https?://[^\s)\"']+", ln)
        if ln_urls and not any(u.rstrip(".,;") in keep for u in ln_urls):
            continue
        new_lines.append(ln)
    return "\n".join(new_lines).strip(), checked, len(keep)


for path in sys.argv[1:]:
    try:
        data = json.load(open(path, encoding="utf-8", errors="replace"))
    except Exception:
        continue
    for f in data.get("findings", []) or []:
        evidence, checked, kept = filter_evidence(f)
        title = str(f.get("title") or "")
        cat = str(f.get("category") or "")
        if cat in ("endpoint-discovery", "content-discovery") and checked and kept == 0:
            # every referenced URL was just the SPA soft-404 fallback page
            continue
        if checked and kept != checked:
            title = re.sub(r"\(\d+\)", f"({kept})", title)
        cols = [f.get("severity", "info"), title, f.get("target", "") or "",
                cat, evidence or "", f.get("remediation", "") or "", path]
        clean = lambda s: str(s).replace("\x1f", " ").replace("\n", " ").replace("\r", " ")[:800]
        print("\x1f".join(clean(c) for c in cols))
PY
    )
}
run_engine() {
    [ "$USE_BBT" = 1 ] || return 0
    if [ "$QUICK" = 1 ]; then
        log "quick mode: skipping BBT engine (-m auto)"
        return 0
    fi
    have bbt || { warn "bbt engine not found in PATH; skipping -m auto"; return 0; }
    # bbt-auto already captured the authorization gate; skip the engine's
    # duplicate interactive legal prompt so it works from GUI/scripts.
    local args=(-t "$TARGET" -m auto --authorized --skip-legal --no-color -o "$OUT/engine"
                --rate "$RATE" --timeout "$TIMEOUT" --command-timeout 120
                --max-paths 200 --max-pages 15 --crawl-depth 2)
    if [ "$DEEP" = 1 ]; then
        args+=(--deep)
    else
        # The engine's crawler + path discovery can spend many minutes on an
        # SPA (e.g. Juice Shop) without adding findings. Bound it for the
        # normal run; --deep restores full crawling.
        args+=(--no-crawl --max-paths 100 --max-pages 8 --max-injection-urls 6 --max-injection-params 4)
    fi
    [ -n "$SCOPE" ] && [ -f "$SCOPE" ] && args+=(--scope-file "$SCOPE")
    # On small/lab targets the full optional-tool sweep can stall for minutes;
    # only run it in deep mode.
    [ "$DEEP" = 1 ] || args+=(--no-optional-tools)
    # Loopback / RFC1918 targets are already authorised through the scope
    # file, so pass the engine's --allow-private gate automatically for them.
    if [ "$MODE" = network ] || [ "$MODE" = iot ] || [ "$ALLOW_PRIVATE" = 1 ] \
            || [ "$(target_is_private "$TARGET")" = "1" ]; then
        args+=(--allow-private)
    fi
    run_limit 600 "BBT engine (-m auto)" bbt "${args[@]}"
    if [ "$DRY" = 0 ]; then import_engine_findings; fi
}

run_intel() {
    # Correlate collected fingerprints with recent Exploit-DB / CISA KEV data
    # and actively test any matched CVE IDs with nuclei's safe CVE templates.
    [ "$USE_INTEL" = 1 ] || return 0
    local intel=()
    if [ -n "$INTEL_SCRIPT" ]; then
        intel=(python3 "$INTEL_SCRIPT")
    elif have bbt-intel; then
        intel=(bbt-intel)
    else
        warn "bbt-intel not found; skipping threat-intel correlation"
        return 0
    fi
    local fp="$OUT/recon/fingerprint.txt" f
    : >"$fp"
    for f in "$OUT/recon/live.txt" "$OUT/recon/web-live.txt" "$OUT/recon/alive.txt" \
             "$OUT/scan/open-ports.tsv" "$OUT"/scan/whatweb_*.txt "$OUT"/scan/sslscan_*.txt \
             "$OUT"/scan/nmap-*.txt; do
        [ -f "$f" ] || continue
        printf '\n# %s\n' "$(basename "$f")" >>"$fp"
        head -c 120000 "$f" >>"$fp" 2>/dev/null || true
    done
    if [ ! -s "$fp" ]; then
        log "no target fingerprints available; skipping threat-intel correlation"
        return 0
    fi
    if [ "$DRY" = 1 ]; then
        log "[dry-run] threat-intel correlation (Exploit-DB + CISA KEV) and CVE template checks"
        return 0
    fi

    local cache="${BBT_INTEL_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/bbt-intel}/catalog.json"
    if [ ! -s "$cache" ] || [ -n "$(find "$cache" -mtime +1 2>/dev/null)" ]; then
        run_limit 180 "Threat intel sync (Exploit-DB + CISA KEV)" "${intel[@]}" sync --quiet
    fi

    local jout="$OUT/recon/intel-matches.json" md="$OUT/recon/intel-matches.md" kdays=180
    [ "$DEEP" = 1 ] && kdays=365
    log "Threat intel correlation (recent Exploit-DB + CISA KEV)"
    if ! timeout 120 "${intel[@]}" match --tech-file "$fp" --kev-days "$kdays" --limit 30 \
            --format json --write-md "$md" >"$jout" 2>>"$AGENT_LOG"; then
        warn "threat-intel matching failed; see $AGENT_LOG"
        return 0
    fi
    local nmatches
    nmatches=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1])).get("matches",[])))' "$jout" 2>/dev/null || echo 0)
    [ -n "$md" ] && [ -f "$md" ] && log "intel matches: $nmatches (see recon/intel-matches.md)"
    while IFS=$'\t' read -r sev title evidence remediation cves; do
        [ -n "$title" ] || continue
        add_finding "$MODE" "$TARGET" "$title" "${sev:-info}" "UNCONFIRMED" "$evidence" "$remediation"
    done < <(python3 - "$jout" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8", errors="replace"))
except Exception:
    sys.exit(0)
clean = lambda s: str(s).replace("\t", " ").replace("\n", " ").strip()
for m in data.get("matches", []):
    ev = m.get("evidence", "")
    cves = ",".join(m.get("cves") or [])
    if cves:
        ev += f" [CVEs: {cves}]"
    title = f"Intel ({m.get('source','?')}): {m.get('title','')}"
    print("\t".join(clean(x)[:500] for x in (m.get("severity", "info"), title, ev,
                                                m.get("remediation", ""), cves)))
PY
    )

    # Active, non-destructive version checks for the matched CVE IDs.
    local cves="" liveurls="$OUT/recon/live-urls.txt"
    cves=$(python3 - "$jout" <<'PY'
import json, re, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8", errors="replace"))
except Exception:
    sys.exit(0)
ids = []
for m in data.get("matches", []):
    for c in m.get("cves") or []:
        c = c.upper()
        if re.fullmatch(r"CVE-\d{4}-\d{4,7}", c) and c not in ids:
            ids.append(c)
print(",".join(ids[:15]))
PY
    )
    if [ -n "$cves" ] && [ -s "$liveurls" ] && have nuclei && [ "${#cves}" -le 200 ]; then
        run_limit 300 "nuclei CVE checks for matched intel ($cves)" nuclei -l "$liveurls" \
            -id "$cves" -etags intrusive,dos,fuzz,bruteforce,default-login,headless \
            -timeout 5 -retries 0 -ni -rl "$RATE" -c 10 -o "$OUT/scan/nuclei-intel.txt"
        import_nuclei "$OUT/scan/nuclei-intel.txt" "$MODE" "Nuclei (recent CVE)"
    elif [ -n "$cves" ]; then
        log "matched CVEs ($cves) have no runnable nuclei check on this target type; listed for manual verification"
    fi
}

run_exploit_phase() {
    [ -n "$EXPLOIT_SCRIPT" ] || { warn "bbt-exploit not found; skipping PoC phase"; return 0; }
    local host="$1"
    [ -n "$SCOPE" ] || return 0
    run_limit 600 "Exploit verification (bbt-exploit, safe-only)" \
        bash "$EXPLOIT_SCRIPT" --target "$host" --scope "$SCOPE" --run-dir "$OUT" \
        --authorized --safe-only
    if [ "$DRY" = 0 ]; then import_exploit_evidence; fi
}

# ---------------------------------------------------------------------------
# web pipeline
# ---------------------------------------------------------------------------
is_ip() {
    case "$1" in *:*) return 0 ;; esac
    printf '%s' "$1" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'
}
target_is_private() {
    python3 - "$1" <<'PY'
import ipaddress, sys
from urllib.parse import urlparse
raw = sys.argv[1].strip()
host = urlparse(raw).hostname if "://" in raw else raw.split("/", 1)[0]
if host:
    host = host.rsplit("@", 1)[-1]
    if host.startswith("["):
        host = host[1:host.find("]")]
    elif host.count(":") == 1:
        host = host.split(":", 1)[0]
if host == "localhost":
    print("1")
else:
    try:
        ip = ipaddress.ip_address(host or "")
        print("1" if (ip.is_private or ip.is_loopback or ip.is_link_local) else "0")
    except ValueError:
        print("0")
PY
}
web_host() { printf '%s' "$1" | sed -E 's#^[a-zA-Z][a-zA-Z0-9+.-]*://##; s#[/?#].*$##; s#^[^@]*@##'; }
web_authority() { printf '%s' "$1" | sed -E 's#^[a-zA-Z][a-zA-Z0-9+.-]*://##; s#[/?#].*$##'; }

pipeline_web() {
    local target="$1" host auth domain first_url
    host=$(web_host "$target"); host=${host%%:*}
    auth=$(web_authority "$target"); auth=${auth%%@*}
    domain="$host"
    log "Target class: web ($host)"

    # --- recon ---------------------------------------------------------
    local subs="$OUT/recon/subdomains.txt"
    printf '%s\n' "$host" >"$subs"
    # Passive subdomain enumeration only makes sense for a domain; running it
    # for an IP target hangs on the passive sources until the timeout.
    if [ "$QUICK" = 0 ] && have subfinder && ! is_ip "$host" && [ "$host" != "localhost" ]; then
        run_limit 180 "subfinder $domain" subfinder -d "$domain" -silent -o "$OUT/recon/subfinder.txt"
        [ -s "$OUT/recon/subfinder.txt" ] && sort -u "$subs" "$OUT/recon/subfinder.txt" -o "$subs"
    fi
    local inscope="$OUT/recon/subdomains.in-scope.txt"
    : >"$inscope"
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        scope_allows "$name" "$SCOPE" && printf '%s\n' "$name" >>"$inscope"
    done <"$subs"
    grep -qxF "$host" "$inscope" 2>/dev/null || printf '%s\n' "$host" >>"$inscope"
    sort -u "$inscope" -o "$inscope"
    log "in-scope hosts: $(wc -l <"$inscope")"

    local liveurls="$OUT/recon/live-urls.txt" hx="" probe_list="$OUT/recon/probe-list.txt"
    hx=$(pick_httpx || true)
    # Keep the host entries for subdomain discovery, but probe the exact target
    # URL as well: it may carry a non-default port or scheme that would be
    # lost if httpx only received the bare hostname.
    cp "$inscope" "$probe_list"
    case "$target" in
        http://*|https://*) grep -qxF "$target" "$probe_list" || printf '%s\n' "$target" >>"$probe_list" ;;
    esac
    if [ -n "$hx" ]; then
        run_limit 300 "httpx probing" "$hx" -l "$probe_list" -silent -title -tech-detect \
            -status-code -web-server -o "$OUT/recon/live.txt"
        grep -oE 'https?://[^[:space:]]+' "$OUT/recon/live.txt" 2>/dev/null | sort -u >"$liveurls" || true
    else
        warn "ProjectDiscovery httpx (httpx-toolkit) not found; probing only the target URL"
    fi
    if [ ! -s "$liveurls" ]; then
        case "$target" in
            http://*|https://*) printf '%s\n' "$target" >"$liveurls" ;;
            *) printf 'https://%s\nhttp://%s\n' "$auth" "$auth" >"$liveurls" ;;
        esac
    fi
    cp "$liveurls" "$OUT/recon/alive.txt" 2>/dev/null || true
    first_url=$(head -n1 "$liveurls")

    # --- fingerprint / TLS --------------------------------------------
    local n=0 u safe hp
    while IFS= read -r u; do
        [ -n "$u" ] || continue
        n=$((n + 1))
        [ "$n" -gt 3 ] && [ "$QUICK" = 1 ] && break
        [ "$n" -gt 8 ] && break
        safe=$(printf '%s' "$u" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-70)
        if have whatweb; then
            run_limit 60 "whatweb $u" bash -c 'whatweb -a 3 "$1" >"$2" 2>&1' _ "$u" "$OUT/scan/whatweb_$safe.txt"
        fi
        case "$u" in
            https://*)
                local hp; hp=${u#https://}; hp=${hp%%/*}
                case "$hp" in *:*) ;; *) hp="$hp:443" ;; esac
                if [ "$QUICK" = 0 ] && have sslscan; then
                    run_limit 90 "sslscan $hp" bash -c 'sslscan "$1" >"$2" 2>&1' _ "$hp" "$OUT/scan/sslscan_$safe.txt"
                fi ;;
        esac
    done <"$liveurls"

    # --- crawling + vulnerability scans --------------------------------
    if [ "$DEEP" = 1 ] && have katana; then
        run_limit 300 "katana crawl" katana -list "$liveurls" -silent -jc -d 2 -rl "$RATE" \
            -o "$OUT/recon/crawl.txt"
    fi
    if have nuclei; then
        # Tiered nuclei sets so every mode finishes inside its time budget:
        #   quick  - high/critical exposure/config/misconfig (~1.4k requests)
        #   normal - medium/high/critical exposure/config/misconfig (~3.7k)
        #   deep   - full template corpus, all severities
        # Low/medium header/config gaps are already covered by bbt-audit and
        # bbt-surface, and matched CVEs are checked separately by run_intel.
        if [ "$QUICK" = 1 ]; then
            run_limit 300 "nuclei templates (quick set)" nuclei -l "$liveurls" \
                -tags exposure,config,misconfig -severity high,critical \
                -etags intrusive,fuzz,bruteforce,dos,default-login,headless \
                -timeout 4 -retries 0 -ni -rl "$RATE" -c 10 -o "$OUT/scan/nuclei.txt"
        elif [ "$DEEP" = 1 ]; then
            run_limit 1200 "nuclei templates (deep, full corpus)" nuclei -l "$liveurls" \
                -severity low,medium,high,critical \
                -etags intrusive,fuzz,bruteforce,dos,default-login,headless \
                -timeout 5 -retries 1 -ni -rl "$RATE" -c 10 -o "$OUT/scan/nuclei.txt"
        else
            run_limit 420 "nuclei templates (balanced set)" nuclei -l "$liveurls" \
                -tags exposure,config,misconfig -severity medium,high,critical \
                -etags intrusive,fuzz,bruteforce,dos,default-login,headless \
                -timeout 5 -retries 0 -ni -rl "$RATE" -c 10 -o "$OUT/scan/nuclei.txt"
        fi
        if [ "$DRY" = 0 ]; then import_nuclei "$OUT/scan/nuclei.txt" web; fi
    fi
    if have dalfox; then
        run_limit 300 "dalfox XSS scan" dalfox file "$liveurls" --silence --workers 10 \
            -o "$OUT/scan/dalfox.txt"
    fi
    # nikto, ffuf and commix are slow (several minutes each at a polite rate)
    # and are the noisiest tools on SPA targets, so they run only in --deep.
    if [ "$DEEP" = 1 ]; then
        if have nikto && [ -n "$first_url" ]; then
            run_limit 300 "nikto $first_url" nikto -h "$first_url" -maxtime 240s -o "$OUT/scan/nikto.txt"
        fi
        if have ffuf && [ -n "$first_url" ] && [ -f /usr/share/seclists/Discovery/Web-Content/common.txt ]; then
            # -ac auto-calibrates against soft-404/SPA responses.
            run_limit 300 "ffuf content discovery" ffuf -u "${first_url%/}/FUZZ" \
                -w /usr/share/seclists/Discovery/Web-Content/common.txt -ac \
                -rate "$RATE" -mc 200,204,301,302,401,403 -o "$OUT/scan/ffuf.json" -of json
        fi
        if have commix && [ -n "$first_url" ]; then
            run_limit 300 "commix injection check" commix --url="$first_url" --batch --output-dir="$OUT/scan/commix"
        fi
    fi

    # --- passive audit + surface checks --------------------------------
    if [ -n "$first_url" ]; then
        if have bbt-audit; then
            run_limit 300 "bbt-audit (passive web audit)" bbt-audit --target "$first_url" \
                --scope "$SCOPE" --authorized --timeout "$TIMEOUT" --outdir "$OUT/audit"
            [ "$DRY" = 0 ] && import_audit
        fi
        if have bbt-surface; then
            run_limit 180 "bbt-surface (headers, discovery, JS bundles)" \
                env HOME="$OUT/surface" bbt-surface --target "$first_url" --scope "$SCOPE" \
                --authorized --timeout "$TIMEOUT"
            [ "$DRY" = 0 ] && import_surface
        fi
    fi

    # --- recent public exploit / KEV intelligence -----------------------
    run_intel

    # --- BBT engine autonomous run -------------------------------------
    run_engine

    # --- exploit verification ------------------------------------------
    local xhost=${host:-$target}
    run_exploit_phase "$xhost"
}

# ---------------------------------------------------------------------------
# network / IoT pipeline
# ---------------------------------------------------------------------------
declare -A PORT_SEV=(
    [23]=high [2323]=high [21]=medium [69]=medium [111]=medium [135]=medium
    [139]=medium [445]=high [1433]=medium [1521]=medium [2049]=medium
    [2375]=high [2376]=high [3306]=medium [3389]=high [5432]=medium
    [5900]=high [5901]=high [6379]=high [11211]=high [27017]=high
    [9200]=high [9300]=high [5985]=high [5986]=high [1883]=high [8883]=medium
    [502]=high [102]=high [47808]=high [7547]=high [554]=medium [8554]=medium
    [5353]=low [1900]=low [5683]=medium [8123]=medium [1880]=medium
    [5000]=medium [8086]=medium [6668]=medium [22]=low [25]=low [161]=low
)
port_sev() { printf '%s' "${PORT_SEV[$1]:-low}"; }

is_web_port() {
    case "$1" in
        80|443|8000|8008|8080|8081|8123|8443|8888|8889|9000|9090|9443|3000|5000|5001|7001|7070|50000) return 0 ;;
        *) return 1 ;;
    esac
}
is_tls_port() { case "$1" in 443|8443|9443) return 0 ;; *) return 1 ;; esac; }
is_iot_port() {
    case "$1" in
        80|443|8000|8008|8080|8081|8123|8443|8888|5000|8086|1880|7547|1883|8883|5683|5684|554|8554|502|102|47808|23|6668|5353|1900|9200) return 0 ;;
        *) return 1 ;;
    esac
}

nmap_scan_type() { if [ "$(id -u)" -eq 0 ]; then printf '%s' "-sS"; else printf '%s' "-sT"; fi; }

# Kali ships the Python "httpx" CLI and the ProjectDiscovery probe as
# "httpx-toolkit"; prefer the latter (it is the one that understands -l).
pick_httpx() {
    if command -v httpx-toolkit >/dev/null 2>&1; then
        printf 'httpx-toolkit'; return 0
    fi
    if command -v httpx >/dev/null 2>&1 && httpx -h 2>&1 | grep -qE '^[[:space:]]*-l,|--list'; then
        printf 'httpx'; return 0
    fi
    return 1
}

parse_nmap_ports() {
    local file=$1
    python3 - "$file" <<'PY'
import re, sys
host = ""
for raw in open(sys.argv[1], encoding="utf-8", errors="replace"):
    line = raw.rstrip("\n")
    m = re.match(r"Nmap scan report for (.+?)(?: \(([^)]+)\))?$", line)
    if m:
        host = m.group(2) or m.group(1)
        continue
    m = re.match(r"^(\d+)/(tcp|udp)\s+open(?:\|filtered)?\s+(\S+)\s*(.*)$", line)
    if m and host:
        port, proto, svc, ver = m.groups()
        clean = lambda s: s.replace("\t", " ").strip()
        print("\t".join(clean(x) for x in (host, port, proto, svc, ver[:120])))
PY
}

pipeline_network() {
    local target="$1"
    [ "$MODE" = iot ] && QUICK=0
    log "Target class: $MODE ($target)"
    local hosts="$OUT/recon/hosts.txt"
    : >"$hosts"
    local scan_type; scan_type=$(nmap_scan_type)
    local single=0
    if [ "$(printf '%s' "$target" | grep -c '/')" -eq 0 ]; then single=1; fi

    # --- host discovery for ranges -------------------------------------
    if [ "$single" = 0 ]; then
        local prefix
        prefix=$(python3 - "$target" <<'PY'
import ipaddress, sys
try:
    n = ipaddress.ip_network(sys.argv[1], strict=False)
    print(n.prefixlen)
except Exception:
    print(0)
PY
)
        if [ "$prefix" -gt 0 ] && [ "$prefix" -lt 24 ] && [ "$single" = 0 ]; then
            die "CIDR $target is too broad (/$prefix); narrow the scope to /24 or smaller"
        fi
        run_limit 300 "nmap host discovery" nmap -sn -PE -PS22,80,443,445,3389 -T4 \
            -oN "$OUT/recon/ping-sweep.txt" "$target"
        if [ "$DRY" = 0 ]; then
            python3 - "$OUT/recon/ping-sweep.txt" <<'PY' >"$hosts"
import re, sys
try:
    lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines()
except OSError:
    lines = []
for line in lines:
    m = re.match(r"Nmap scan report for (?:.+? \()?([0-9a-fA-F:.]+)\)?$", line)
    if m:
        print(m.group(1))
PY
        fi
        if [ ! -s "$hosts" ]; then
            printf '%s\n' "$target" >"$hosts"
            warn "no live hosts answered discovery; scanning the range with -Pn"
        fi
        log "hosts: $(wc -l <"$hosts")"
    else
        local h="$target"; h=${h%%/*}
        printf '%s\n' "$h" >"$hosts"
    fi

    # --- port scan ------------------------------------------------------
    if [ "$DRY" = 1 ]; then
        if [ "$single" = 1 ]; then
            run_limit 900 "nmap port/service scan" nmap -Pn "$scan_type" -T4 --top-ports 1000 \
                -sV --version-light -oN "$OUT/scan/nmap-target.txt" "$target"
        else
            run_limit 900 "nmap range scan" nmap -Pn "$scan_type" -T4 --top-ports 200 \
                -sV --version-light --open -oN "$OUT/scan/nmap-range.txt" "$target"
        fi
        return 0
    fi
    if [ "$single" = 1 ]; then
        run_limit 900 "nmap port/service scan" nmap -Pn "$scan_type" -T4 --top-ports 1000 \
            -sV --version-light -oN "$OUT/scan/nmap-target.txt" "$target"
    else
        run_limit 900 "nmap range scan" nmap -Pn "$scan_type" -T4 --top-ports 200 \
            -sV --version-light --open -oN "$OUT/scan/nmap-range.txt" "$target"
    fi
    cat "$OUT"/scan/nmap-*.txt >"$OUT/scan/nmap-all.txt" 2>/dev/null || true
    : >"$OUT/scan/open-ports.tsv"
    local f
    for f in "$OUT"/scan/nmap-*.txt; do
        [ -f "$f" ] || continue
        parse_nmap_ports "$f" >>"$OUT/scan/open-ports.tsv"
    done
    sort -u "$OUT/scan/open-ports.tsv" -o "$OUT/scan/open-ports.tsv"
    log "open ports: $(wc -l <"$OUT/scan/open-ports.tsv")"

    # --- classify open ports -------------------------------------------
    declare -A HOST_PORTS=()
    local weburls="$OUT/recon/live-urls.txt"
    : >"$weburls"
    local ad_host=""
    while IFS=$'\t' read -r host port proto service version; do
        [ -n "$port" ] || continue
        local sev; sev=$(port_sev "$port")
        if is_web_port "$port"; then
            sev=info
            local scheme=http; is_tls_port "$port" && scheme=https
            local hurl=$host; case "$host" in *:*) hurl="[$host]" ;; esac
            printf '%s://%s:%s\n' "$scheme" "$hurl" "$port" >>"$weburls"
        fi
        add_finding "$MODE" "$host:$port/$proto" "Exposed service: ${service:-unknown}${version:+ $version}" \
            "$sev" "UNCONFIRMED" "port $port/$proto open (see scan/open-ports.tsv)" \
            "Close the port if not needed, firewall it to trusted networks and enforce authentication/patching."
        local cur="${HOST_PORTS[$host]:-}"
        HOST_PORTS[$host]="${cur:+$cur,}$port"
        case "$port" in 88|389|445|3268|5985|5986) [ -z "$ad_host" ] && ad_host=$host ;; esac
    done <"$OUT/scan/open-ports.tsv"
    sort -u "$weburls" -o "$weburls" 2>/dev/null || true

    # --- web checks on discovered HTTP(S) ports ------------------------
    local hx=""; hx=$(pick_httpx || true)
    if [ -s "$weburls" ] && [ -n "$hx" ]; then
        local live_web="$OUT/recon/web-live.txt"
        run_limit 180 "httpx web probe on discovered ports" "$hx" -l "$weburls" -silent \
            -title -tech-detect -status-code -web-server -o "$live_web"
        if [ "$DRY" = 0 ]; then
            grep -oE 'https?://[^[:space:]]+' "$live_web" 2>/dev/null | sort -u >"$weburls.live" || true
            [ -s "$weburls.live" ] && mv "$weburls.live" "$weburls"
        fi
    fi
    if [ -s "$weburls" ] && [ "$DRY" = 0 ]; then
        local firstweb; firstweb=$(head -n1 "$weburls")
        if have nuclei; then
            if [ "$QUICK" = 1 ]; then
                run_limit 300 "nuclei on discovered web services (quick set)" nuclei -l "$weburls" \
                    -tags exposure,config,misconfig -severity high,critical \
                    -etags intrusive,fuzz,bruteforce,dos,default-login,headless \
                    -timeout 4 -retries 0 -ni -rl "$RATE" -c 10 -o "$OUT/scan/nuclei.txt"
            elif [ "$DEEP" = 1 ]; then
                run_limit 1200 "nuclei on discovered web services (deep)" nuclei -l "$weburls" \
                    -severity low,medium,high,critical -etags intrusive,fuzz,bruteforce,dos,default-login,headless \
                    -timeout 5 -retries 1 -ni -rl "$RATE" -c 10 -o "$OUT/scan/nuclei.txt"
            else
                run_limit 420 "nuclei on discovered web services (balanced set)" nuclei -l "$weburls" \
                    -tags exposure,config,misconfig -severity medium,high,critical \
                    -etags intrusive,fuzz,bruteforce,dos,default-login,headless \
                    -timeout 5 -retries 0 -ni -rl "$RATE" -c 10 -o "$OUT/scan/nuclei.txt"
            fi
            import_nuclei "$OUT/scan/nuclei.txt" "$MODE"
        fi
        if [ "$QUICK" = 0 ] && have nikto; then
            run_limit 240 "nikto on $firstweb" nikto -h "$firstweb" -maxtime 180s -o "$OUT/scan/nikto.txt"
        fi
        if have bbt-audit; then
            run_limit 240 "bbt-audit on $firstweb" bbt-audit --target "$firstweb" --scope "$SCOPE" \
                --authorized --timeout "$TIMEOUT" --outdir "$OUT/audit"
            import_audit
        fi
    fi

    # --- AD / SMB ------------------------------------------------------
    if [ -n "$ad_host" ] && have enum4linux-ng; then
        run_limit 180 "enum4linux-ng $ad_host" bash -c 'enum4linux-ng -A "$1" >"$2" 2>&1' \
            _ "$ad_host" "$OUT/scan/enum4linux-$(slug "$ad_host").txt"
        add_finding "$MODE" "$ad_host" "SMB/LDAP/AD services exposed" "medium" "UNCONFIRMED" \
            "see scan/enum4linux-$(slug "$ad_host").txt" \
            "Restrict SMB/LDAP/WinRM to management networks, disable SMBv1 and require signing."
    fi

    # --- IoT / smart-home / ICS probes ---------------------------------
    if [ -n "$IOT_SCRIPT" ] && [ "$DRY" = 0 ]; then
        local h ports
        for h in "${!HOST_PORTS[@]}"; do
            ports="${HOST_PORTS[$h]}"
            log "IoT/OT probes on $h (ports $ports)"
            while IFS=$'\t' read -r sev title status evidence remediation; do
                [ -n "$title" ] || continue
                add_finding iot "$h" "$title" "${sev:-info}" "${status:-UNCONFIRMED}" \
                    "$evidence" "$remediation"
            done < <(timeout 120 python3 "$IOT_SCRIPT" --host "$h" --ports "$ports" 2>>"$AGENT_LOG" || true)
        done
    fi

    # --- recent public exploit / KEV intelligence -----------------------
    run_intel

    # --- BBT engine + exploit verification -----------------------------
    run_engine
    local xhost="$target"; xhost=${xhost%%/*}
    run_exploit_phase "$xhost"
}

# ---------------------------------------------------------------------------
# local system pipeline (read-only self audit)
# ---------------------------------------------------------------------------
pipeline_system() {
    local target="local" ev="$OUT/evidence-system"
    mkdir -p "$ev"
    log "Target class: system (local machine $(hostname))"
    if [ "$DRY" = 1 ]; then
        log "[dry-run] would audit listeners, sudo, SUID, capabilities, docker/lxd groups, SSH config and cron permissions"
        return 0
    fi

    { uname -a; echo; cat /etc/os-release 2>/dev/null; echo; id; hostname; } >"$ev/host.txt"
    add_finding system "$target" "Host fingerprint collected" "info" "INFO" "evidence-system/host.txt" \
        "Informational - used to correlate kernel and package versions with known issues."

    # ---- listening services ----
    if have ss; then ss -tulpn 2>/dev/null >"$ev/listening.txt"; else netstat -tulpn 2>/dev/null >"$ev/listening.txt" || true; fi
    local laddr port proc sev
    while IFS=$'\t' read -r laddr port proc; do
        [ -n "$port" ] || continue
        sev=$(port_sev "$port")
        case "$port" in 53|67|68|123|137|138|161|631|5353|1900) continue ;; esac
        case "$laddr" in 127.*|"[::1]"|"::1"|\[::ffff:127.*) continue ;; esac
        add_finding system "$target" "Network-reachable local service: port $port (${proc:-unknown})" \
            "$sev" "UNCONFIRMED" "$laddr:$port ${proc:-} (see evidence-system/listening.txt)" \
            "Bind the service to 127.0.0.1, firewall it, or disable it if not required."
    done < <(python3 - "$ev/listening.txt" <<'PY'
import re, sys
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    parts = line.split()
    if len(parts) < 5 or parts[0] not in ("tcp", "udp"):
        continue
    local = parts[4]
    m = re.search(r":(\d+)$", local)
    if not m:
        continue
    port = m.group(1)
    addr = local[:m.start()].strip("[]")
    proc = ""
    if len(parts) > 6:
        proc = " ".join(parts[6:])
    print(f"{addr}\t{port}\t{proc}")
PY
    )

    # ---- sudo rights ----
    local sudo_out; sudo_out=$(sudo -n -l 2>/dev/null || true)
    printf '%s\n' "$sudo_out" >"$ev/sudo.txt"
    if printf '%s\n' "$sudo_out" | grep -qE 'NOPASSWD:[[:space:]]*ALL'; then
        add_finding system "$target" "Passwordless sudo grants full root access" "critical" "CONFIRMED" \
            "sudo -n -l reports NOPASSWD: ALL (evidence-system/sudo.txt)" \
            "Remove NOPASSWD: ALL, scope sudoers entries to specific commands and require a password."
    elif printf '%s\n' "$sudo_out" | grep -q 'NOPASSWD'; then
        add_finding system "$target" "Passwordless sudo entries present" "high" "CONFIRMED" \
            "sudo -n -l lists NOPASSWD commands (evidence-system/sudo.txt)" \
            "Audit every NOPASSWD command for argument injection and restrict it."
    elif printf '%s\n' "$sudo_out" | grep -q 'may run'; then
        add_finding system "$target" "User has sudo rights" "info" "INFO" \
            "see evidence-system/sudo.txt" "Review sudoers rules for over-broad commands."
    fi

    # ---- SUID / capabilities ----
    timeout 20 find /usr/bin /usr/sbin /usr/libexec /usr/local /bin /sbin /opt /snap /var /root /tmp \
        -xdev -type f -perm -4000 2>/dev/null | sort >"$ev/suid.txt" || true
    local suid_count; suid_count=$(wc -l <"$ev/suid.txt")
    add_finding system "$target" "SUID binaries enumerated ($suid_count)" "info" "INFO" \
        "evidence-system/suid.txt" "Verify each SUID binary is up to date; remove uncommon ones."
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "$f" in
            /usr/bin/*|/usr/sbin/*|/bin/*|/sbin/*|/usr/lib/*|/usr/libexec/*|/snap/*) continue ;;
        esac
        add_finding system "$target" "Unusual SUID binary outside system paths: $f" "medium" "UNCONFIRMED" \
            "see evidence-system/suid.txt" "Remove the SUID bit unless explicitly required."
    done < <(grep -vE '^/(usr/)?(bin|sbin|lib|libexec|snap)/' "$ev/suid.txt" | head -n 20)

    if have getcap; then
        timeout 8 getcap -r /usr/bin /usr/sbin /bin /sbin /opt /usr/local 2>/dev/null | head -n 100 >"$ev/capabilities.txt" || true
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            case "$line" in
                *cap_setuid*|*cap_setgid*|*cap_dac_read_search*|*cap_sys_admin*|*cap_sys_ptrace*|*cap_net_admin*)
                    add_finding system "$target" "Powerful file capability: ${line%% *}" "high" "UNCONFIRMED" \
                        "$line (see evidence-system/capabilities.txt)" \
                        "Remove the capability or restrict the binary to root-only execution." ;;
            esac
        done <"$ev/capabilities.txt"
    fi

    # ---- privilege escalation groups / sockets ----
    local groups; groups=$(id -nG 2>/dev/null || true)
    printf '%s\n' "$groups" >"$ev/groups.txt"
    if [ -S /var/run/docker.sock ] && [ -w /var/run/docker.sock ]; then
        add_finding system "$target" "Writable docker socket allows root-equivalent access" "critical" "CONFIRMED" \
            "/var/run/docker.sock is writable by $(id -un)" \
            "Remove the user from the docker group; use rootless Docker or a restricted API proxy."
    elif printf '%s' " $groups " | grep -qw docker; then
        add_finding system "$target" "User is in the docker group" "high" "CONFIRMED" \
            "id -nG: $groups" "Docker group is root-equivalent; remove membership unless required."
    fi
    printf '%s' " $groups " | grep -qw lxd && \
        add_finding system "$target" "User is in the lxd group" "high" "CONFIRMED" "id -nG: $groups" \
            "LXD group membership allows container-based root escalation; remove it."
    printf '%s' " $groups " | grep -qw disk && \
        add_finding system "$target" "User is in the disk group" "high" "CONFIRMED" "id -nG: $groups" \
            "Disk group grants raw block-device access; remove it."

    local extra0; extra0=$(awk -F: '$3 == 0 && $1 != "root" {print $1}' /etc/passwd 2>/dev/null)
    [ -n "$extra0" ] && add_finding system "$target" "Extra UID 0 account(s): $extra0" "critical" "CONFIRMED" \
        "/etc/passwd (evidence-system/host.txt)" "Remove or lock any non-root UID 0 account immediately."
    [ -w /etc/passwd ] && add_finding system "$target" "/etc/passwd is writable by $(id -un)" "critical" "CONFIRMED" \
        "test -w /etc/passwd" "Restore root-only ownership and permissions on /etc/passwd."

    # ---- SSH / cron / home permissions ----
    if [ -r /etc/ssh/sshd_config ]; then
        grep -Ei '^[[:space:]]*(PermitRootLogin|PasswordAuthentication|PermitEmptyPasswords)[[:space:]]+' \
            /etc/ssh/sshd_config >"$ev/ssh-config.txt" 2>/dev/null || true
        if grep -qiE '^[[:space:]]*PermitRootLogin[[:space:]]+yes' /etc/ssh/sshd_config; then
            add_finding system "$target" "SSH allows root login" "medium" "UNCONFIRMED" \
                "sshd_config: PermitRootLogin yes" "Set PermitRootLogin no/prohibit-password."
        fi
        if grep -qiE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes' /etc/ssh/sshd_config; then
            add_finding system "$target" "SSH allows password authentication" "low" "UNCONFIRMED" \
                "sshd_config: PasswordAuthentication yes" "Prefer key-based authentication and disable passwords."
        fi
    fi
    local d
    for d in /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/cron.weekly /etc/cron.monthly /var/spool/cron/crontabs; do
        [ -w "$d" ] && add_finding system "$target" "Writable scheduled-task directory: $d" "high" "CONFIRMED" \
            "test -w $d" "Restrict $d to root ownership with mode 700."
    done

    # ---- BBT inventory ----
    have bbt-os-doctor && timeout 8 bbt-os-doctor --summary >"$ev/bbt-doctor.txt" 2>&1 || true
    have bbt-os-tune && timeout 10 bbt-os-tune --status >"$ev/bbt-tune.txt" 2>&1 || true
    add_finding system "$target" "Local system audit completed" "info" "INFO" \
        "evidence-system/ evidence collected" \
        "Fix confirmed privilege-escalation findings first, then review exposed listeners and SUID binaries."
}

# ---------------------------------------------------------------------------
# Android pipeline
# ---------------------------------------------------------------------------
pipeline_android() {
    local apk="$1" base
    base=$(basename "$apk"); base=${base%.*}
    log "Target class: android ($apk)"
    if [ "$DRY" = 1 ]; then
        run_limit 0 "bbt-workflow android" bbt-workflow android --apk "$apk"
        return 0
    fi
    have bbt-workflow || { warn "bbt-workflow not installed; cannot analyze APK"; return 0; }
    local wf_log="$OUT/scan/android-workflow.log"
    run_limit 600 "APK analysis (apktool + jadx)" bash -c 'bbt-workflow android --apk "$1" >"$2" 2>&1' _ "$apk" "$wf_log"
    local wf_dir
    wf_dir=$(ls -dt "$RUNS"/android-"$base"-* 2>/dev/null | head -n1)
    if [ -n "$wf_dir" ] && [ -d "$wf_dir" ]; then
        cp -a "$wf_dir/." "$OUT/scan/android/" 2>/dev/null || { mkdir -p "$OUT/scan/android"; cp -a "$wf_dir/." "$OUT/scan/android/"; }
        local endpoints=0 secrets=0
        [ -f "$wf_dir/endpoints.txt" ] && endpoints=$(wc -l <"$wf_dir/endpoints.txt")
        [ -f "$wf_dir/secrets.txt" ] && secrets=$(wc -l <"$wf_dir/secrets.txt")
        add_finding android "$apk" "Hard-coded secret candidates in APK ($secrets)" \
            "$([ "$secrets" -gt 0 ] && echo high || echo info)" "UNCONFIRMED" \
            "scan/android/secrets.txt" "Rotate any real credentials and move secrets to server-side storage."
        add_finding android "$apk" "Endpoints extracted from APK ($endpoints)" "info" "INFO" \
            "scan/android/endpoints.txt" "Review endpoints for IDOR/authz issues before testing them in scope."
        local e
        while IFS= read -r e; do
            [ -n "$e" ] || continue
            add_finding android "$e" "Endpoint in APK: $e" "info" "INFO" "scan/android/endpoints.txt" \
                "Confirm ownership/scope before testing this endpoint."
        done < <(head -n 15 "$wf_dir/endpoints.txt" 2>/dev/null)
    else
        warn "could not locate bbt-workflow android output; see $wf_log"
    fi
}

# ---------------------------------------------------------------------------
# execute
# ---------------------------------------------------------------------------
{
    printf 'bbt-auto %s\n' "$VERSION"
    printf 'target: %s\nmode: %s\nscope: %s\nout: %s\nauthorized: %s\ndeep: %s quick: %s rate: %s\n' \
        "$TARGET" "$MODE" "${SCOPE:-none}" "$OUT" "$AUTHORIZED" "$DEEP" "$QUICK" "$RATE"
} >>"$AGENT_LOG"

printf '%s== bbt-auto ==%s target=%s class=%s\n' "$BOLD" "$OFF" "$TARGET" "$MODE"
info "run directory: $OUT"

case "$MODE" in
    web)     pipeline_web "$TARGET" ;;
    network|iot) pipeline_network "$TARGET" ;;
    system)  pipeline_system ;;
    android) pipeline_android "$TARGET" ;;
esac

if [ "$DRY" = 1 ]; then
    info "dry-run complete; nothing was sent to the target"
    exit 0
fi

ln -sfn "$OUT" "$RUNS/latest" 2>/dev/null || true

# ---------------------------------------------------------------------------
# unified report + summary
# ---------------------------------------------------------------------------
if [ -n "$REPORT_SCRIPT" ]; then
    python3 "$REPORT_SCRIPT" --target "$TARGET" --out "$OUT" --mode "$MODE" \
        ${SCOPE:+--scope "$SCOPE"} 2>>"$AGENT_LOG" || warn "report generator failed; see $AGENT_LOG"
else
    warn "bbt-auto-report.py not found; falling back to bbt-report.py"
    local_report="$(find_script bbt-report.py || true)"
    [ -n "$local_report" ] && python3 "$local_report" --target "$TARGET" --out "$OUT" || true
fi

TOTAL=$(( $(wc -l <"$FINDINGS_FILE" 2>/dev/null || echo 0) ))
CONFIRMED=$(awk -F'\t' '$6=="CONFIRMED"{n++} END{print n+0}' "$FINDINGS_FILE")
HIGH=$(awk -F'\t' 'tolower($5)=="high"||tolower($5)=="critical"{n++} END{print n+0}' "$FINDINGS_FILE")
printf '\n%s== summary ==%s\n' "$BOLD" "$OFF"
printf '  findings: %s total, %s confirmed, %s high/critical\n' "$TOTAL" "$CONFIRMED" "$HIGH"
printf '  report:   %s\n' "$OUT/report/report.md"
printf '  raw data: %s\n' "$OUT"
exit 0
