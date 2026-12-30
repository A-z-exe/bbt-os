#!/usr/bin/env bash
# bbt-credtest - scope-gated web login form password test (authorized targets only).
#
#   bbt-credtest --target http://127.0.0.1:8080/login --scope ~/scope.txt --authorized
#   bbt-credtest --target https://app.example.com/login --scope ~/scope.txt --authorized --tor
#   bbt-credtest --target ... --scope ... --authorized --proxy 127.0.0.1:9050
#   bbt-credtest --check-scope https://app.example.com/login --scope ~/scope.txt
#   bbt-credtest --target ... --login admin --wordlist ~/Desktop/crunch_list.txt
#
# Wraps thc-hydra's http-post-form / https-post-form module behind the same
# scope gate used by bbt-audit: the target MUST match an entry in the scope
# file, and --authorized (or typing AUTHORIZED) is required before any packet
# is sent. Nothing runs outside that gate.
#
# Routing:
#   --tor              route every connection through the local Tor SOCKS port
#                      (proxychains4 + /etc/proxychains4.conf)
#   --proxy HOST:PORT  route through an arbitrary SOCKS4/5 proxy instead
#   (no flag)          direct connection, no proxy
#
# Defaults are deliberately conservative: 1 task, 3s wait between attempts,
# one username. This is a login-form tester, not a high-and-wide sprayer.
#
# Results land in a timestamped run directory with hydra's raw output plus a
# plain-text report of any valid pair found.
set -uo pipefail

SELF=$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")
VERSION="$(cat /usr/share/bbt-os/VERSION 2>/dev/null || echo unknown)"

TARGET=""; SCOPE=""; AUTHORIZED=0; CHECK=""; LOCAL=0
USER_FIELD="user"; PASS_FIELD="pass"; FAIL_STRING="invalid"
FORM_PARAMS=""; FORM_PATH=""; LOGIN=""; LOGINS_FILE=""
WORDLIST="${HOME}/Desktop/crunch_list.txt"
TOR=0; PROXY=""; TASKS=1; WAIT=3; TIMEOUT=15
OUTDIR=""; EXTRA=()

while [ $# -gt 0 ]; do
    case "$1" in
        --target) TARGET=${2:-}; shift 2 ;;
        --target=*) TARGET=${1#*=}; shift ;;
        --scope) SCOPE=${2:-}; shift 2 ;;
        --scope=*) SCOPE=${1#*=}; shift ;;
        --authorized|--i-am-authorized) AUTHORIZED=1; shift ;;
        --local) LOCAL=1; shift ;;
        --check-scope) CHECK=${2:-}; shift 2 ;;
        --check-scope=*) CHECK=${1#*=}; shift ;;
        --login) LOGIN=${2:-}; shift 2 ;;
        --login=*) LOGIN=${1#*=}; shift ;;
        --logins) LOGINS_FILE=${2:-}; shift 2 ;;
        --logins=*) LOGINS_FILE=${1#*=}; shift ;;
        --wordlist) WORDLIST=${2:-}; shift 2 ;;
        --wordlist=*) WORDLIST=${1#*=}; shift ;;
        --user-field) USER_FIELD=${2:-}; shift 2 ;;
        --user-field=*) USER_FIELD=${1#*=}; shift ;;
        --pass-field) PASS_FIELD=${2:-}; shift 2 ;;
        --pass-field=*) PASS_FIELD=${1#*=}; shift ;;
        --fail-string) FAIL_STRING=${2:-}; shift 2 ;;
        --fail-string=*) FAIL_STRING=${1#*=}; shift ;;
        --form-params) FORM_PARAMS=${2:-}; shift 2 ;;
        --form-params=*) FORM_PARAMS=${1#*=}; shift ;;
        --form-path) FORM_PATH=${2:-}; shift 2 ;;
        --form-path=*) FORM_PATH=${1#*=}; shift ;;
        --tor) TOR=1; shift ;;
        --proxy) PROXY=${2:-}; shift 2 ;;
        --proxy=*) PROXY=${1#*=}; shift ;;
        -t) TASKS=${2:-1}; shift 2 ;;
        -t=*) TASKS=${1#*=}; shift ;;
        -W) WAIT=${2:-3}; shift 2 ;;
        -W=*) WAIT=${1#*=}; shift ;;
        --tasks) TASKS=${2:-1}; shift 2 ;;
        --tasks=*) TASKS=${1#*=}; shift ;;
        --wait) WAIT=${2:-3}; shift 2 ;;
        --wait=*) WAIT=${1#*=}; shift ;;
        --timeout) TIMEOUT=${2:-15}; shift 2 ;;
        --timeout=*) TIMEOUT=${1#*=}; shift ;;
        --outdir) OUTDIR=${2:-}; shift 2 ;;
        --outdir=*) OUTDIR=${1#*=}; shift ;;
        --) shift; EXTRA+=("$@"); break ;;
        -h|--help) sed -n '2,36p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf '%s[x]%s unknown option: %s (try --help)\n' '\033[31m' '\033[0m' "$1" >&2; exit 1 ;;
    esac
done

RED=$'\033[31m'; GREEN=$'\033[32m'; AMBER=$'\033[33m'; CYAN=$'\033[36m'; DIM=$'\033[2m'; OFF=$'\033[0m'
[ -t 1 ] || { RED=""; GREEN=""; AMBER=""; CYAN=""; DIM=""; OFF=""; }
info() { printf '%s[*]%s %s\n' "$GREEN" "$OFF" "$*"; }
warn() { printf '%s[!]%s %s\n' "$AMBER" "$OFF" "$*"; }
die()  { printf '%s[x]%s %s\n' "$RED" "$OFF" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

norm_host() { printf '%s' "$1" | sed -e 's#^[a-zA-Z][a-zA-Z0-9+.-]*://##' -e 's#/.*$##' -e 's#:.*$##'; }
norm_port() {
    local u=$1 p
    p=$(printf '%s' "$u" | sed -e 's#^[a-zA-Z][a-zA-Z0-9+.-]*://##' -e 's#/.*$##')
    case "$p" in *:*) printf '%s' "${p##*:}" ;; *) printf '' ;; esac
}
norm_path() {
    local u=$1
    case "$u" in */*) : ;; *) printf '%s' "/"; return 0 ;; esac
    u=${u#*://}; u=${u#*/}
    case "$u" in "") u="/" ;; /*) : ;; *) u="/$u" ;; esac
    printf '%s' "$u"
}
norm_scheme() { case "$1" in http://*|https://*) printf '%s' "${1%%://*}" ;; *) printf 'https' ;; esac; }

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
    printf '%s[!]%s Authorized testing only. Type AUTHORIZED to continue: ' "$AMBER" "$OFF"
    local answer; read -r answer
    [ "$answer" = "AUTHORIZED" ] || die "aborted"
}

# --local mode: loopback and RFC1918/ULA/link-local addresses only.
is_private_ip() {
    case "$1" in
        127.*)                     return 0 ;;
        10.*)                      return 0 ;;
        192.168.*)                 return 0 ;;
        172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
        169.254.*)                 return 0 ;;
        ::1|fc*|fd*|fe80*)         return 0 ;;
    esac
    return 1
}

# A host is "local" only if it is an IP literal inside the ranges above, or a
# name whose EVERY A record resolves inside them. Anything that resolves to a
# public address is rejected here and must go through --scope instead.
is_local_host() {
    local host=$1 ips ip
    case "$host" in
        localhost|localhost.*) return 0 ;;
    esac
    if printf '%s' "$host" | grep -Eq '^[0-9]{1,3}(\.[0-9]{1,3}){3}$'; then
        is_private_ip "$host"; return $?
    fi
    ips=$(getent ahostsv4 "$host" 2>/dev/null | awk '{print $1}' | sort -u)
    [ -n "$ips" ] || return 1
    for ip in $ips; do
        is_private_ip "$ip" || return 1
    done
    return 0
}

if [ -n "$CHECK" ]; then
    if [ "$LOCAL" = 1 ]; then
        if is_local_host "$(norm_host "$CHECK")"; then info "local-allowed: $CHECK"; else warn "not a local address: $CHECK"; exit 1; fi
        exit 0
    fi
    [ -n "$SCOPE" ] || die "--scope is required"
    [ -f "$SCOPE" ] || die "scope file not found: $SCOPE"
    if scope_allows "$CHECK" "$SCOPE"; then info "allowed: $CHECK"; else warn "denied: $CHECK"; exit 1; fi
    exit 0
fi

[ -n "$TARGET" ]  || die "--target is required"
if [ "$LOCAL" = 1 ]; then
    [ -n "$SCOPE" ] && warn "--scope is ignored in --local mode"
else
    [ -n "$SCOPE" ] || die "--scope is required (or pass --local for loopback/private targets)"
    [ -f "$SCOPE" ] || die "scope file not found: $SCOPE"
fi
have hydra || die "hydra is required (apt install hydra)"

case "$TARGET" in
    http://*|https://*) URL=$TARGET ;;
    *) URL="https://$TARGET" ;;
esac
SCHEME=$(norm_scheme "$URL"); HOST=$(norm_host "$URL"); PORT=$(norm_port "$URL")
[ -n "$PORT" ] || { [ "$SCHEME" = "http" ] && PORT=80 || PORT=443; }
PATH_=$(norm_path "$URL")
[ -n "$FORM_PATH" ] && PATH_="$FORM_PATH"

if [ "$LOCAL" = 1 ]; then
    is_local_host "$HOST" || die "--local accepts loopback/private addresses only: '$HOST' resolves outside them. Use --scope for public targets."
    info "mode   : local (no scope file, loopback/private targets only)"
else
    scope_allows "$URL" "$SCOPE" || die "$HOST is NOT inside $SCOPE"
    auth_gate
fi

[ -f "$WORDLIST" ] || die "wordlist not found: $WORDLIST"
if [ -n "$LOGIN" ] && [ -n "$LOGINS_FILE" ]; then die "use --login OR --logins, not both"; fi
[ -n "$LOGIN" ] || [ -n "$LOGINS_FILE" ] || die "--login USER or --logins FILE is required"
[ -n "$LOGINS_FILE" ] && [ -f "$LOGINS_FILE" ] || { [ -n "$LOGINS_FILE" ] && die "logins file not found: $LOGINS_FILE"; }

# Routing selection: tor > proxy > direct
ROUTE=()
if [ "$TOR" = 1 ] && [ -n "$PROXY" ]; then die "--tor and --proxy are mutually exclusive"; fi
if [ "$TOR" = 1 ]; then
    have proxychains4 || die "proxychains4 is required for --tor (apt install proxychains4)"
    ROUTE=(proxychains4 -q)
    [ -f /etc/proxychains4.conf ] || warn "/etc/proxychains4.conf missing - proxychains may fail"
    info "routing: Tor (proxychains4)"
elif [ -n "$PROXY" ]; then
    have proxychains4 || die "proxychains4 is required for --proxy"
    PC_CONF=$(mktemp "${TMPDIR:-/tmp}/bbt-credtest-proxy.XXXXXX.conf") || die "cannot create temp proxychains conf"
    trap 'rm -f "$PC_CONF" 2>/dev/null' EXIT
    {
        echo "strict_chain"
        echo "proxy_dns"
        echo "tcp_read_time_out 15000"
        echo "tcp_connect_time_out 8000"
        echo "[ProxyList]"
        case "$PROXY" in
            socks5://*) p=${PROXY#socks5://}; echo "socks5 ${p%%:*} ${p##*:}" ;;
            socks4://*) p=${PROXY#socks4://}; echo "socks4 ${p%%:*} ${p##*:}" ;;
            *:*)        echo "socks5 ${PROXY%%:*} ${PROXY##*:}" ;;
            *)          die "--proxy must be HOST:PORT (or socks4:// / socks5:// prefix)" ;;
        esac
    } >"$PC_CONF"
    ROUTE=(proxychains4 -q -f "$PC_CONF")
    info "routing: proxy $PROXY"
else
    info "routing: direct (no proxy)"
fi

# Build the hydra form spec:  <path>:<params>:F=<fail>
if [ -n "$FORM_PARAMS" ]; then
    PARAMS="$FORM_PARAMS"
else
    PARAMS="${USER_FIELD}=^USER^&${PASS_FIELD}=^PASS^"
fi
FORM="${PATH_}:${PARAMS}:F=${FAIL_STRING}"

if [ "$SCHEME" = "http" ]; then MODULE="http-post-form"; else MODULE="https-post-form"; fi

STAMP=$(date +%Y%m%d-%H%M%S)
RUNS="${XDG_STATE_HOME:-$HOME/.local/state}/bbt-credtest"
[ -n "$OUTDIR" ] && RUNS="$OUTDIR"
SAFE_HOST=$(printf '%s' "$HOST" | tr -c 'A-Za-z0-9._-' '_')
RUN="$RUNS/credtest-$SAFE_HOST-$STAMP"
mkdir -p "$RUN" || die "cannot create run directory: $RUN"

HYDRA_OUT="$RUN/hydra.txt"
REPORT="$RUN/report.md"
LOGINS_ARGS=()
[ -n "$LOGIN" ]  && LOGINS_ARGS=(-l "$LOGIN")
[ -n "$LOGINS_FILE" ] && LOGINS_ARGS=(-L "$LOGINS_FILE")

info "target : $URL"
info "module : $MODULE  (port $PORT)"
info "form   : $FORM"
info "logins : ${LOGIN:-$LOGINS_FILE}"
info "words  : $WORDLIST ($(wc -l <"$WORDLIST" | tr -d ' ') entries)"
info "rate   : -t $TASKS -W ${WAIT}s   (conservative by design)"
info "run    : $RUN"

CMD=("${ROUTE[@]}" hydra "${LOGINS_ARGS[@]}" -P "$WORDLIST" "$HOST" -s "$PORT" \
      -t "$TASKS" -W "$WAIT" -o "$HYDRA_OUT" "$MODULE" "$FORM" "${EXTRA[@]+"${EXTRA[@]}"}")

printf '%s[*]%s command: %s\n' "$CYAN" "$OFF" "${CMD[*]}"
printf '\n'
"${CMD[@]}"
RC=$?
printf '\n'

FOUND=0
if [ -f "$HYDRA_OUT" ] && grep -q 'password:' "$HYDRA_OUT" 2>/dev/null; then
    FOUND=1
fi

{
    echo "# bbt-credtest report"
    echo
    echo "- Target: \`$URL\`"
    echo "- Scope: \`$SCOPE\`"
    echo "- Module: \`$MODULE\` port \`$PORT\`"
    echo "- Form: \`$FORM\`"
    echo "- Routing: $( [ "$TOR" = 1 ] && echo "Tor" || { [ -n "$PROXY" ] && echo "proxy $PROXY" || echo "direct"; } )"
    echo "- Wordlist: \`$WORDLIST\`"
    echo "- Tasks/wait: \`-t $TASKS -W ${WAIT}s\`"
    echo "- Started: \`$STAMP\`"
    echo "- Hydra exit code: \`$RC\`"
    echo "- Valid pair found: \`$([ "$FOUND" = 1 ] && echo YES || echo no)\`"
    echo
    echo "## Result"
    echo
    if [ "$FOUND" = 1 ]; then
        echo '```'
        grep 'password:' "$HYDRA_OUT"
        echo '```'
    else
        echo "_No valid pair found in this wordlist._"
    fi
    echo
    echo "## Scope statement"
    echo
    echo "Target matched \`$SCOPE\`. Testing performed under the authorization"
    echo "declared by the operator (\`--AUTHORIZED\`)."
} >"$REPORT"

printf '\n'
if [ "$FOUND" = 1 ]; then
    info "${GREEN}VALID PAIR FOUND${OFF}"
    grep 'password:' "$HYDRA_OUT" | sed 's/^/    /'
else
    warn "no valid pair found (wordlist exhausted or form condition wrong)"
fi
info "report: $REPORT"
info "hydra : $HYDRA_OUT"
[ "$RC" -ne 0 ] && [ "$FOUND" = 0 ] && warn "hydra exit code $RC - check the form spec with: hydra -U $MODULE"
exit "$RC"
