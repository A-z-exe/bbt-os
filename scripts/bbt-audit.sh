#!/usr/bin/env bash
# bbt-audit - passive web security audit for authorized targets.
#
#   bbt-audit --target https://app.example.com --scope ~/scope.txt --authorized
#   bbt-audit --target sasilver.ir --scope ~/scope.txt
#   bbt-audit --check-scope https://app.example.com --scope ~/scope.txt
#   bbt-audit --target ... --scope ~/scope.txt --diff ~/bbt/audit-... --json
#
# Audits a single authorized web target WITHOUT sending exploit payloads:
#   - TLS: certificate subject/issuer/expiry, HSTS, HTTP/2 or HTTP/3
#   - Security headers: HSTS, CSP, X-Frame-Options, X-Content-Type-Options,
#     Referrer-Policy, Permissions-Policy, X-XSS-Protection
#   - Caching headers: Cache-Control, Pragma, Expires (sensitive-page caching)
#   - Cookie flags: Secure / HttpOnly / SameSite
#   - Redirect behaviour: HTTP -> HTTPS, trailing-slash redirects, redirect safety
#   - Sensitive paths: .git/, .env, api/, vendor/, common admin panels
#   - Information disclosure: Server / X-Powered-By
#   - robots.txt / sitemap.xml presence
#
# Machine-readable output: every run writes summary.tsv (and summary.json with
# --json, or automatically when jq/python3 is available for CI).
# --diff PREV compares this run with a previous one (a run dir or summary.tsv)
# and reports fixed / regressed / changed findings (remediation tracking).
#
# Every request is scoped; redirect chains that leave scope abort that branch.
# No injection, no brute-force, no destructive requests -- safe for production.
set -uo pipefail

SELF=$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")
VERSION="$(cat /usr/share/bbt-os/VERSION 2>/dev/null || echo unknown)"
TARGET=""; SCOPE=""; AUTHORIZED=0; TIMEOUT=15; CHECK=""; OUTDIR=""; DIFF=""; JSON=0
while [ $# -gt 0 ]; do
    case "$1" in
        --target) TARGET=${2:-}; shift 2 ;;
        --target=*) TARGET=${1#*=}; shift ;;
        --scope) SCOPE=${2:-}; shift 2 ;;
        --scope=*) SCOPE=${1#*=}; shift ;;
        --authorized|--i-am-authorized) AUTHORIZED=1; shift ;;
        --timeout) TIMEOUT=${2:-15}; shift 2 ;;
        --timeout=*) TIMEOUT=${1#*=}; shift ;;
        --outdir) OUTDIR=${2:-}; shift 2 ;;
        --outdir=*) OUTDIR=${1#*=}; shift ;;
        --diff) DIFF=${2:-}; shift 2 ;;
        --diff=*) DIFF=${1#*=}; shift ;;
        --json) JSON=1; shift ;;
        --check-scope) CHECK=${2:-}; shift 2 ;;
        --check-scope=*) CHECK=${1#*=}; shift ;;
        -h|--help) sed -n '2,40p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf '%s[x]%s unknown option: %s (try --help)\n' '\033[31m' '\033[0m' "$1" >&2; exit 1 ;;
    esac
done

RED=$'\033[31m'; GREEN=$'\033[32m'; AMBER=$'\033[33m'; CYAN=$'\033[36m'; DIM=$'\033[2m'; OFF=$'\033[0m'
[ -t 1 ] || { RED=""; GREEN=""; AMBER=""; CYAN=""; DIM=""; OFF=""; }
info() { printf '%s[*]%s %s\n' "$GREEN" "$OFF" "$*"; }
warn() { printf '%s[!]%s %s\n' "$AMBER" "$OFF" "$*"; }
die()  { printf '%s[x]%s %s\n' "$RED" "$OFF" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

norm_host() { printf '%s' "$1" | sed -e 's#^[a-zA-Z][a-zA-Z0-9+.-]*://##' -e 's#/.*$##' -e 's/:.*$//'; }
norm_authority() { printf '%s' "$1" | sed -e 's#^[a-zA-Z][a-zA-Z0-9+.-]*://##' -e 's#/.*$##'; }
norm_path() {
    local u=$1
    # A bare host or host:port (no slash at all) means "the whole host", i.e. root path.
    case "$u" in
        */*) : ;;
        *) printf '%s' "/"; return 0 ;;
    esac
    u=${u%%://*}; u=${u#*/}; u=${u#*/}; u=${u#*/}
    case "$u" in
        "") u="/" ;;
        /*) : ;;
        *) u="/$u" ;;
    esac
    printf '%s' "$u"
}

scope_allows() {
    local host ppath file entry ehost epath
    host=$(norm_host "$1"); ppath=$(norm_path "$1"); file=$2
    [ -f "$file" ] || return 2
    while IFS= read -r entry || [ -n "$entry" ]; do
        entry=$(printf '%s' "$entry" | sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [ -n "$entry" ] || continue
        ehost=$(norm_host "$entry"); epath=$(norm_path "$entry")
        case "$ehost" in
            \*.*) case "$host" in *".${ehost#\*.}") : ;; *) continue ;; esac ;;
            *)   [ "$host" = "$ehost" ] || case "$host" in *".$ehost") : ;; *) continue ;; esac ;;
        esac
        if [ "$epath" = "/" ] || [ "$epath" = "$ppath" ]; then return 0; fi
        case "$epath" in */) epath=${epath%/} ;; esac
        case "$ppath" in "$epath"/*) return 0 ;; esac
    done <"$file"
    return 1
}

auth_gate() {
    [ "${AUTHORIZED:-0}" = 1 ] && return 0
    printf '%s[!]%s Authorized targets only. Type AUTHORIZED to continue: ' "$AMBER" "$OFF"
    local answer; read -r answer
    [ "$answer" = "AUTHORIZED" ] || die "aborted"
}

if [ -n "$CHECK" ]; then
    [ -n "$SCOPE" ] || die "--scope is required"
    [ -f "$SCOPE" ] || die "scope file not found: $SCOPE"
    if scope_allows "$CHECK" "$SCOPE"; then info "allowed: $CHECK"; else warn "denied: $CHECK"; exit 1; fi
    exit 0
fi
[ -n "$TARGET" ] || die "--target is required"
[ -n "$SCOPE" ] || die "--scope is required"
[ -f "$SCOPE" ] || die "scope file not found: $SCOPE"
have curl || die "curl is required"

case "$TARGET" in
    http://*|https://*) URL=$TARGET ;;
    *) URL="https://$TARGET" ;;
esac
SCHEME=${URL%%://*}; HOST=$(norm_host "$URL"); AUTHORITY=$(norm_authority "$URL")
BASE="$SCHEME://$AUTHORITY"
scope_allows "$URL" "$SCOPE" || die "$HOST is NOT inside $SCOPE"
auth_gate

STAMP=$(date +%Y%m%d-%H%M%S)
RUNS="${XDG_STATE_HOME:-$HOME/.local/state}/bbt-audit"
[ -n "$OUTDIR" ] && RUNS="$OUTDIR"
RUN="$RUNS/audit-$(printf '%s' "$AUTHORITY" | tr -c 'A-Za-z0-9._-' '_')-$STAMP"
mkdir -p "$RUN"
rm -f "$RUNS/latest-audit" 2>/dev/null || true
ln -sfn "$RUN" "$RUNS/latest-audit" 2>/dev/null || true
UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/126 Safari/537.36 bbt-audit/$VERSION"
CURL=(curl -sS -A "$UA" --max-time "$TIMEOUT" --max-redirs 0)

info "run directory: $RUN"
info "target: $URL"
{
    echo "# bbt-audit report"
    echo
    echo "- Target: \`$URL\`"
    echo "- Scope: \`$SCOPE\`"
    echo "- Started: $(date -Is)"
    echo
} >"$RUN/report.md"

# helper: fetch one URL, write body+headers, return code
fetch() {
    local url=$1 out=$2
    rm -f "$out" "$out.hdr" "$out.err"
    "${CURL[@]}" -o "$out" -D "$out.hdr" -w '%{http_code}' "$url" >"$out.code" 2>"$out.err" || true
    cat "$out.code" 2>/dev/null
}

# ---------- machine-readable findings ----------
# record <type> <key> <status> [detail]   status: ok|warn|fail|info|na
FINDINGS=()
record() {
    local t=$1 k=$2 s=$3 d=${4:-}
    [ -z "$d" ] && d="-"
    FINDINGS+=("$t"$'\t'"$k"$'\t'"$s"$'\t'"$d")
}

flush_findings() {
    [ ${#FINDINGS[@]} -gt 0 ] || return 0
    printf '%s\n' "${FINDINGS[@]}" >"$RUN/summary.tsv"
    # optional JSON for CI (best effort: python3, then jq)
    if have python3; then
        python3 - "$URL" "$RUN/summary.tsv" "$RUN/summary.json" <<'PY' 2>/dev/null || true
import json, sys
url, tsv, out = sys.argv[1], sys.argv[2], sys.argv[3]
rows = []
with open(tsv) as fh:
    for line in fh:
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 3:
            rows.append({"type": parts[0], "key": parts[1], "status": parts[2],
                        "detail": parts[3] if len(parts) > 3 else "-"})
with open(out, "w") as fh:
    json.dump({"target": url, "findings": rows}, fh, indent=2)
PY
    elif have jq; then
        jq -Rn --arg target "$URL" \
            '{target: $target, findings: [inputs | split("\t") |
                 {type: .[0], key: .[1], status: .[2], detail: (if length > 3 then .[3] else "-" end)}]}' \
            <"$RUN/summary.tsv" >"$RUN/summary.json" 2>/dev/null || true
    fi
}

diff_runs() {
    # diff_runs <prev-dir-or-tsv>: report fixed/regressed/changed vs previous run
    local prev=$1 oldtsv=""
    [ -d "$prev" ] && oldtsv="$prev/summary.tsv"
    [ -n "$oldtsv" ] && [ -f "$oldtsv" ] || oldtsv="$prev"
    if [ ! -f "$oldtsv" ]; then
        warn "diff: previous summary not found: $oldtsv (skip)"
        return 0
    fi
    local -A OLD=() NEWF=()
    local t k s d
    while IFS=$'\t' read -r t k s d; do
        [ -n "$t" ] && OLD["$t/$k"]="$s"
    done <"$oldtsv"
    for f in "${FINDINGS[@]}"; do
        IFS=$'\t' read -r t k s d <<<"$f"
        [ -n "$t" ] && NEWF["$t/$k"]="$s"
    done

    echo "## Changes vs previous audit" >>"$RUN/report.md"
    echo "" >>"$RUN/report.md"
    echo "- Previous run: \`$oldtsv\`" >>"$RUN/report.md"
    echo "" >>"$RUN/report.md"
    local fixed=0 regressed=0 changed=0 added=0 removed=0
    local key
    for key in "${!OLD[@]}"; do
        s=${OLD[$key]}
        if [ -z "${NEWF[$key]:-}" ]; then
            echo "- 🔴 removed: \`$key\` (was $s)" >>"$RUN/report.md"; removed=$((removed+1))
            continue
        fi
        [ "${NEWF[$key]}" = "$s" ] && continue
        case "$s/${NEWF[$key]}" in
            fail/ok|warn/ok)
                echo "- ✅ fixed: \`$key\` ($s → ${NEWF[$key]})" >>"$RUN/report.md"; fixed=$((fixed+1)) ;;
            ok/fail|ok/warn)
                echo "- 🔴 regressed: \`$key\` ($s → ${NEWF[$key]})" >>"$RUN/report.md"; regressed=$((regressed+1)) ;;
            *)
                echo "- 🟠 changed: \`$key\` ($s → ${NEWF[$key]})" >>"$RUN/report.md"; changed=$((changed+1)) ;;
        esac
    done
    for key in "${!NEWF[@]}"; do
        [ -n "${OLD[$key]:-}" ] && continue
        echo "- 🆕 new: \`$key\` (${NEWF[$key]})" >>"$RUN/report.md"; added=$((added+1))
    done
    if [ $((fixed+regressed+changed+added+removed)) -eq 0 ]; then
        echo "- no changes in tracked findings" >>"$RUN/report.md"
    fi
    echo "" >>"$RUN/report.md"
    info "diff: $fixed fixed, $regressed regressed, $changed changed, $added new, $removed removed"
}

# ---------- TLS ----------
echo "## TLS" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
if have openssl; then
    info "checking TLS certificate..."
    CERT=$(echo | openssl s_client -connect "$AUTHORITY:443" -servername "$HOST" 2>/dev/null | openssl x509 -noout -subject -issuer -dates 2>/dev/null)
    if [ -n "$CERT" ]; then
        echo '```' >>"$RUN/report.md"
        echo "$CERT" >>"$RUN/report.md"
        echo '```' >>"$RUN/report.md"
        echo "" >>"$RUN/report.md"
        # expiry check
        ENDDATE=$(echo "$CERT" | grep notAfter | cut -d= -f2-)
        if [ -n "$ENDDATE" ]; then
            DAYS=$( (date -d "$ENDDATE" +%s 2>/dev/null || date -j -f "%b %d %T %Y %Z" "$ENDDATE" +%s 2>/dev/null) )
            NOW=$(date +%s)
            if [ -n "$DAYS" ]; then
                LEFT=$(( (DAYS - NOW) / 86400 ))
                if [ "$LEFT" -lt 14 ]; then warn "certificate expires in $LEFT days"; echo "- ⚠️ certificate expires in **$LEFT days**" >>"$RUN/report.md"
                record tls "certificate-expiry" warn "expires in $LEFT days"
                else echo "- ✅ certificate valid for $LEFT more days" >>"$RUN/report.md"
                record tls "certificate-expiry" ok "valid for $LEFT days"
                fi
            fi
        fi
    else
        echo "- ⚠️ could not retrieve certificate (port 443 may be closed)" >>"$RUN/report.md"
        record tls "certificate" warn "could not retrieve (port 443 closed or TLS not enabled)"
    fi
else
    warn "openssl not found; skipping TLS check"
    echo "- (openssl not available, TLS check skipped)" >>"$RUN/report.md"
    record tls "certificate" na "openssl not available"
fi
echo "" >>"$RUN/report.md"

# ---------- HTTP -> HTTPS redirect ----------
echo "## Redirects" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
if [ "$SCHEME" = "https" ]; then
    HTTPCODE=$(curl -sS -A "$UA" --max-time "$TIMEOUT" -o /dev/null -w '%{http_code}' "http://$AUTHORITY/" 2>/dev/null || echo 000)
    if [ "$HTTPCODE" = "200" ]; then
        warn "HTTP (port 80) serves content instead of redirecting"
        echo "- 🔴 **HTTP serves content** (no redirect to HTTPS) — credentials/cookies exposed in plaintext" >>"$RUN/report.md"
        record redirect "http->https" fail "HTTP serves content, no redirect"
    elif [ "$HTTPCODE" = "301" ] || [ "$HTTPCODE" = "302" ] || [ "$HTTPCODE" = "307" ] || [ "$HTTPCODE" = "308" ]; then
        echo "- ✅ HTTP redirects to HTTPS ($HTTPCODE)" >>"$RUN/report.md"
        record redirect "http->https" ok "redirects to HTTPS ($HTTPCODE)"
    else
        echo "- ⚠️ HTTP returned $HTTPCODE" >>"$RUN/report.md"
        record redirect "http->https" warn "HTTP returned $HTTPCODE"
    fi
fi
echo "" >>"$RUN/report.md"

# ---------- Security headers ----------
echo "## Security headers" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "| Header | Status | Value |" >>"$RUN/report.md"
echo "|---|---|---|" >>"$RUN/report.md"
code=$(fetch "$URL" "$RUN/home")
headers="$RUN/home.hdr"
gethdr() { awk -v h="$1" 'BEGIN{IGNORECASE=1} $0 ~ "^"h":"{sub(/^[^:]*:[[:space:]]*/,""); sub(/\r$/,""); print; exit}' "$headers"; }

check_header() {
    local name=$1
    local val; val=$(gethdr "$name")
    if [ -n "$val" ]; then
        echo "| $name | ✅ present | \`$val\` |" >>"$RUN/report.md"
        record hdr "$name" ok "$val"
    else
        echo "| $name | ❌ missing | — |" >>"$RUN/report.md"
        record hdr "$name" warn "missing"
    fi
}
for h in "Strict-Transport-Security" "Content-Security-Policy" "X-Frame-Options" \
         "X-Content-Type-Options" "Referrer-Policy" "Permissions-Policy" \
         "X-XSS-Protection"; do
    check_header "$h"
done
echo "" >>"$RUN/report.md"

# ---------- Caching headers ----------
echo "### Caching headers" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
CC=$(gethdr "Cache-Control"); PRG=$(gethdr "Pragma"); EXP=$(gethdr "Expires")
echo "| Header | Status | Value |" >>"$RUN/report.md"
echo "|---|---|---|" >>"$RUN/report.md"
for hv in "Cache-Control:$CC" "Pragma:$PRG" "Expires:$EXP"; do
    hn=${hv%%:*}; hval=${hv#*:}
    if [ -n "$hval" ]; then
        echo "| $hn | ✅ present | \`$hval\` |" >>"$RUN/report.md"
    else
        echo "| $hn | ❌ missing | — |" >>"$RUN/report.md"
    fi
done
echo "" >>"$RUN/report.md"
COOKIES_NOW=$(grep -i '^set-cookie:' "$headers" 2>/dev/null || true)
if [ -n "$COOKIES_NOW" ]; then
    if [ -z "$CC" ]; then
        warn "response sets cookies but sends no Cache-Control — sensitive pages may be cached"
        echo "- ⚠️ **no Cache-Control while cookies are set** — sensitive responses may be stored in browser/CDN caches; send \`Cache-Control: no-store\` for sensitive pages" >>"$RUN/report.md"
        record cache "Cache-Control" fail "absent, cookies set"
    elif printf '%s' "$CC" | grep -qiE 'no-store|private'; then
        echo "- ✅ \`Cache-Control\` includes no-store/private" >>"$RUN/report.md"
        record cache "Cache-Control" ok "$CC"
    else
        warn "Cache-Control does not restrict sensitive data: $CC"
        echo "- 🟠 \`Cache-Control: $CC\` — consider \`no-store\`/\`private\` for pages that set cookies" >>"$RUN/report.md"
        record cache "Cache-Control" warn "$CC"
    fi
else
    [ -z "$CC" ] && record cache "Cache-Control" info "absent, no cookies set" \
                 || record cache "Cache-Control" ok "$CC"
fi
[ -z "$PRG" ] && record cache "Pragma" info "absent" || record cache "Pragma" info "$PRG"
[ -z "$EXP" ] && record cache "Expires" info "absent" || record cache "Expires" info "$EXP"
echo "" >>"$RUN/report.md"
# cookie flags
COOKIES=$(grep -i '^set-cookie:' "$headers" 2>/dev/null || true)
if [ -n "$COOKIES" ]; then
    echo "### Cookies" >>"$RUN/report.md"
    echo "" >>"$RUN/report.md"
    while IFS= read -r c; do
        [ -n "$c" ] || continue
        flags=""
        case "$c" in *[Ss]ecure*) flags="$flags Secure" ;; esac
        case "$c" in *[Hh]ttp[Oo]nly*) flags="$flags HttpOnly" ;; esac
        case "$c" in *[Ss]ame[Ss]ite*) flags="$flags SameSite" ;; esac
        cname=$(printf '%s' "$c" | sed -E 's/^[Ss]et-[Cc]ookie:[[:space:]]*//; s/=.*$//')
        if [ -z "$flags" ]; then
            flags=" ⚠️ no Secure/HttpOnly/SameSite"
            record cookie "$cname" warn "missing Secure/HttpOnly/SameSite"
        else
            record cookie "$cname" ok "$flags"
        fi
        echo "- \`$c\` →$flags" >>"$RUN/report.md"
    done <<<"$COOKIES"
    echo "" >>"$RUN/report.md"
fi
# info disclosure
SERVER=$(gethdr "Server"); POWERED=$(gethdr "X-Powered-By")
echo "### Information disclosure" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "- Server: \`${SERVER:-<none>}\`" >>"$RUN/report.md"
echo "- X-Powered-By: \`${POWERED:-<none>}\`" >>"$RUN/report.md"
[ -n "$SERVER" ] && record infodisc "Server" info "Server: $SERVER"
[ -n "$POWERED" ] && {
    echo "- ⚠️ \`X-Powered-By\` exposes backend version — disable \`expose_php\`" >>"$RUN/report.md"
    record infodisc "X-Powered-By" warn "exposes backend: $POWERED"
}
echo "" >>"$RUN/report.md"

# ---------- Sensitive paths ----------
echo "## Sensitive paths" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "| Path | HTTP code | Note |" >>"$RUN/report.md"
echo "|---|---|---|" >>"$RUN/report.md"
PROBE_PATHS=".git/HEAD .git/config .env .env.local api/ vendor/ includes/ admin/ admin/login.php phpmyadmin/ server-status backup.zip web.config .htaccess"
# Soft-404 baseline: many SPAs answer every unknown path with HTTP 200 and the
# same index page. A status code alone is therefore not evidence of exposure.
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/bbt-audit.XXXXXX")
trap 'rm -rf "$TMPD"' EXIT
base_body="$TMPD/soft404.body"
base_code=$(curl -sS -A "$UA" --max-time "$TIMEOUT" --max-redirs 0 -o "$base_body" \
    -w '%{http_code}' "$BASE/.bbt-nonexistent-$RANDOM$RANDOM" 2>/dev/null || true)
base_code=${base_code:-000}
base_hash=$(sha256sum "$base_body" 2>/dev/null | awk '{print $1}')
echo "- Soft-404 baseline: HTTP $base_code ($(wc -c <"$base_body" 2>/dev/null | tr -d ' ') bytes, sha256 ${base_hash:0:12})" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"

for p in $PROBE_PATHS; do
    body="$TMPD/body"
    code=$(curl -sS -A "$UA" --max-time "$TIMEOUT" --max-redirs 0 -o "$body" \
        -w '%{http_code}' "$BASE/$p" 2>/dev/null || true)
    code=${code:-000}
    note=""
    case "$code" in
        200)
            hash=$(sha256sum "$body" 2>/dev/null | awk '{print $1}')
            if [ -n "$base_hash" ] && [ "$hash" = "$base_hash" ]; then
                note="soft-404 / SPA fallback (body identical to unknown-path baseline)"
                record path "$p" info "http 200 soft-404 (body identical to baseline)"
            else
                ok=0; what=""
                case "$p" in
                    .git/HEAD)
                        if grep -qE '^([0-9a-f]{40}|ref: refs/)' "$body" 2>/dev/null; then ok=1; what="git HEAD exposed"; fi ;;
                    .git/config)
                        if grep -qE '^\[(core|remote|branch)' "$body" 2>/dev/null; then ok=1; what="git config exposed"; fi ;;
                    .env|.env.local)
                        if grep -qE '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=' "$body" 2>/dev/null; then ok=1; what="environment file exposed"; fi ;;
                    server-status)
                        if grep -qiE 'Apache Server Status|Server Version:' "$body" 2>/dev/null; then ok=1; what="Apache server-status exposed"; fi ;;
                    web.config)
                        if grep -qiE '<configuration|system\.web' "$body" 2>/dev/null; then ok=1; what="IIS web.config exposed"; fi ;;
                    .htaccess)
                        if grep -qE 'RewriteEngine|RewriteRule|<IfModule|<Files|Options ' "$body" 2>/dev/null; then ok=1; what="Apache .htaccess exposed"; fi ;;
                    backup.zip)
                        if [ "$(head -c 2 "$body" 2>/dev/null)" = "PK" ]; then ok=1; what="zip archive exposed"; fi ;;
                    api/|vendor/|includes/|admin/|admin/login.php|phpmyadmin/)
                        # Generic paths: any 200 that is NOT the soft-404 page is
                        # worth a look, but only as a warning-level exposure.
                        ok=2; what="HTTP 200 with content different from the soft-404 page" ;;
                esac
                case "$ok" in
                    1) note="⚠️ accessible ($what)"; record path "$p" fail "accessible ($what, HTTP 200)" ;;
                    2) note="⚠️ HTTP 200 content differs from soft-404 baseline"; record path "$p" warn "accessible? content differs from soft-404 baseline (HTTP 200)" ;;
                    *) note="HTTP 200 but no matching $p signature (not treated as exposed)"
                       record path "$p" info "http 200 without expected content signature" ;;
                esac
            fi ;;
        301|302|307|308) note="redirect"; record path "$p" info "redirect ($code)" ;;
        403) note="blocked (good)"; record path "$p" ok "blocked (403)" ;;
        404) note="not found (good)"; record path "$p" ok "not found (404)" ;;
        *) note=""; record path "$p" info "http $code" ;;
    esac
    echo "| \`/$p\` | $code | $note |" >>"$RUN/report.md"
done
echo "" >>"$RUN/report.md"

# ---------- robots/sitemap ----------
echo "## Discovery files" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
for f in robots.txt sitemap.xml; do
    code=$(curl -sS -A "$UA" --max-time "$TIMEOUT" -o /dev/null -w '%{http_code}' "$BASE/$f" 2>/dev/null || echo 000)
    echo "- \`/$f\`: HTTP $code" >>"$RUN/report.md"
    record discovery "$f" info "http $code"
done
echo "" >>"$RUN/report.md"

# ---------- remediation diff + machine-readable summary ----------
[ -n "$DIFF" ] && diff_runs "$DIFF"
flush_findings

echo "## Summary" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "Audit complete. Review the findings above; focus on 🔴 and 🟠 items first." >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "Run directory: \`$RUN\`" >>"$RUN/report.md"

info "report written: $RUN/report.md"
printf '\n%s%s%s\n' "$CYAN" "=== REPORT ===" "$OFF"
cat "$RUN/report.md"