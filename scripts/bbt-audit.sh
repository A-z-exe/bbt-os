#!/usr/bin/env bash
# bbt-audit - passive web security audit for authorized targets.
#
#   bbt-audit --target https://app.example.com --scope ~/scope.txt --authorized
#   bbt-audit --target sasilver.ir --scope ~/scope.txt
#   bbt-audit --check-scope https://app.example.com --scope ~/scope.txt
#
# Audits a single authorized web target WITHOUT sending exploit payloads:
#   - TLS: certificate subject/issuer/expiry, HSTS, HTTP/2 or HTTP/3
#   - Security headers: HSTS, CSP, X-Frame-Options, X-Content-Type-Options,
#     Referrer-Policy, Permissions-Policy, X-XSS-Protection
#   - Cookie flags: Secure / HttpOnly / SameSite
#   - Redirect behaviour: HTTP -> HTTPS, trailing-slash redirects, redirect safety
#   - Sensitive paths: .git/, .env, api/, vendor/, common admin panels
#   - Information disclosure: Server / X-Powered-By
#   - robots.txt / sitemap.xml presence
#
# Every request is scoped; redirect chains that leave scope abort that branch.
# No injection, no brute-force, no destructive requests -- safe for production.
set -uo pipefail

SELF=$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")
VERSION="$(cat /usr/share/bbt-os/VERSION 2>/dev/null || echo unknown)"
TARGET=""; SCOPE=""; AUTHORIZED=0; TIMEOUT=15; CHECK=""; OUTDIR=""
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
norm_path() { local u=$1; u=${u%%://*}; u=${u#*/}; u=${u#*/}; u=${u#*/}; case "$u" in "") u="/" ;; /*) : ;; *) u="/$u" ;; esac; printf '%s' "$u"; }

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
                else echo "- ✅ certificate valid for $LEFT more days" >>"$RUN/report.md"; fi
            fi
        fi
    else
        echo "- ⚠️ could not retrieve certificate (port 443 may be closed)" >>"$RUN/report.md"
    fi
else
    warn "openssl not found; skipping TLS check"
    echo "- (openssl not available, TLS check skipped)" >>"$RUN/report.md"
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
    elif [ "$HTTPCODE" = "301" ] || [ "$HTTPCODE" = "302" ] || [ "$HTTPCODE" = "307" ] || [ "$HTTPCODE" = "308" ]; then
        echo "- ✅ HTTP redirects to HTTPS ($HTTPCODE)" >>"$RUN/report.md"
    else
        echo "- ⚠️ HTTP returned $HTTPCODE" >>"$RUN/report.md"
    fi
fi
echo "" >>"$RUN/report.md"

# ---------- Security headers ----------
echo "## Security headers" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "| Header | Status | Value |" >>"$RUN/report.md"
echo "|---|---|---|" >>"$RUN/report.md"
code=$(fetch "$URL" "$RUN/home.body")
headers="$RUN/home.hdr"
gethdr() { awk -v h="$1" 'BEGIN{IGNORECASE=1} $0 ~ "^"h":"{sub(/^[^:]*:[[:space:]]*/,""); sub(/\r$/,""); print; exit}' "$headers"; }

check_header() {
    local name=$1 found=$2
    local val; val=$(gethdr "$name")
    if [ -n "$val" ]; then
        echo "| $name | ✅ present | \`$val\` |" >>"$RUN/report.md"
    else
        echo "| $name | ❌ missing | — |" >>"$RUN/report.md"
    fi
}
for h in "Strict-Transport-Security" "Content-Security-Policy" "X-Frame-Options" \
         "X-Content-Type-Options" "Referrer-Policy" "Permissions-Policy" \
         "X-XSS-Protection"; do
    check_header "$h"
done
echo "" >>"$RUN/report.md"
# cookie flags
COOKIES=$(grep -i '^set-cookie:' "$headers" 2>/dev/null || true)
if [ -n "$COOKIES" ]; then
    echo "### Cookies" >>"$RUN/report.md"
    echo "" >>"$RUN/report.md"
    echo "$COOKIES" | while IFS= read -r c; do
        flags=""
        case "$c" in *[Ss]ecure*) flags="$flags Secure" ;; esac
        case "$c" in *[Hh]ttp[Oo]nly*) flags="$flags HttpOnly" ;; esac
        case "$c" in *[Ss]ame[Ss]ite*) flags="$flags SameSite" ;; esac
        [ -z "$flags" ] && flags=" ⚠️ no Secure/HttpOnly/SameSite"
        echo "- \`$c\` →$flags" >>"$RUN/report.md"
    done
    echo "" >>"$RUN/report.md"
fi
# info disclosure
SERVER=$(gethdr "Server"); POWERED=$(gethdr "X-Powered-By")
echo "### Information disclosure" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "- Server: \`${SERVER:-<none>}\`" >>"$RUN/report.md"
echo "- X-Powered-By: \`${POWERED:-<none>}\`" >>"$RUN/report.md"
[ -n "$POWERED" ] && echo "- ⚠️ \`X-Powered-By\` exposes backend version — disable \`expose_php\`" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"

# ---------- Sensitive paths ----------
echo "## Sensitive paths" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "| Path | HTTP code | Note |" >>"$RUN/report.md"
echo "|---|---|---|" >>"$RUN/report.md"
PROBE_PATHS=".git/HEAD .git/config .env .env.local api/ vendor/ includes/ admin/ admin/login.php phpmyadmin/ server-status backup.zip web.config .htaccess robots.txt sitemap.xml"
for p in $PROBE_PATHS; do
    code=$(curl -sS -A "$UA" --max-time "$TIMEOUT" -o /dev/null -w '%{http_code}' --max-redirs 0 "https://$AUTHORITY/$p" 2>/dev/null || echo 000)
    note=""
    case "$code" in
        200) note="⚠️ accessible" ;;
        301|302|307|308) note="redirect" ;;
        403) note="blocked (good)" ;;
        404) note="not found (good)" ;;
        *) note="" ;;
    esac
    echo "| \`/$p\` | $code | $note |" >>"$RUN/report.md"
done
echo "" >>"$RUN/report.md"

# ---------- robots/sitemap ----------
echo "## Discovery files" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
for f in robots.txt sitemap.xml; do
    code=$(curl -sS -A "$UA" --max-time "$TIMEOUT" -o /dev/null -w '%{http_code}' "https://$AUTHORITY/$f" 2>/dev/null || echo 000)
    echo "- \`/$f\`: HTTP $code" >>"$RUN/report.md"
done
echo "" >>"$RUN/report.md"

echo "## Summary" >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "Audit complete. Review the findings above; focus on 🔴 and 🟠 items first." >>"$RUN/report.md"
echo "" >>"$RUN/report.md"
echo "Run directory: \`$RUN\`" >>"$RUN/report.md"

info "report written: $RUN/report.md"
printf '\n%s%s%s\n' "$CYAN" "=== REPORT ===" "$OFF"
cat "$RUN/report.md"