#!/usr/bin/env bash
# bbt-header-check - Check HTTP security headers for authorized targets.
# Usage: bbt-header-check --target <url> --scope <scope.txt> --out <dir> [--authorized]
set -uo pipefail

usage() {
    cat <<'EOF'
Usage: bbt-header-check --target <url> --scope <scope.txt> --out <dir> [options]

  --target     Full URL to test (http:// or https://)
  --scope      File with in-scope hosts, one per line (*.example.com allowed)
  --out        Output directory for report
  --authorized Required confirmation that testing is authorized
  -h, --help   Show this help

Only run against systems you own or have explicit written permission to test.
EOF
}

TARGET=""; SCOPE=""; OUT=""; AUTHORIZED=0
while [ $# -gt 0 ]; do
    case "$1" in
        --target) TARGET=${2:-}; shift 2 ;;
        --scope) SCOPE=${2:-}; shift 2 ;;
        --out) OUT=${2:-}; shift 2 ;;
        --authorized) AUTHORIZED=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[ -n "$TARGET" ] && [ -n "$SCOPE" ] && [ -n "$OUT" ] || { usage >&2; exit 2; }
[ "$AUTHORIZED" -eq 1 ] || { echo "ERROR: --authorized is required." >&2; exit 2; }
[ -f "$SCOPE" ] || { echo "ERROR: scope file not found: $SCOPE" >&2; exit 2; }

# Extract host:port from target URL for scope matching
TARGET_HOSTPORT=""
if printf '%s' "$TARGET" | grep -qiE '^https?://'; then
    # Remove protocol
    TARGET_HOSTPORT=$(printf '%s' "$TARGET" | sed -E 's/^https?:\/\///')
else
    TARGET_HOSTPORT="$TARGET"
fi
# Remove path/query if present
TARGET_HOSTPORT=$(printf '%s' "$TARGET_HOSTPORT" | cut -d'/' -f1)

# Scope gate
in_scope=0
while IFS= read -r line || [ -n "$line" ]; do
    line=$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    case "$line" in ''|\#*) continue ;; esac
    case "$line" in
        \*.*) suffix=${line#\*}; case "$TARGET_HOSTPORT" in *"$suffix") in_scope=1 ;; esac ;;
        *) [ "$TARGET_HOSTPORT" = "$line" ] && in_scope=1 ;;
    esac
done <"$SCOPE"
[ "$in_scope" -eq 1 ] || { echo "ERROR: target '$TARGET_HOSTPORT' is not in scope." >&2; exit 3; }

# Ensure URL has scheme
if ! printf '%s' "$TARGET" | grep -qiE '^https?://'; then
    TARGET="https://$TARGET"
fi

mkdir -p "$OUT"
REPORT="$OUT/header-check-results.md"

log() { printf '\033[1;36m[*]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
ok() { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }

log "Scope verified: $TARGET"
log "Output directory: $OUT"

# Headers to check (OWASP recommended baseline)
HEADERS=(
    "Content-Security-Policy"
    "Strict-Transport-Security"
    "X-Frame-Options"
    "X-Content-Type-Options"
    "Referrer-Policy"
    "Permissions-Policy"
    "X-XSS-Protection"
    "Cache-Control"
    "Pragma"
    "Expires"
)

log "Checking security headers on $TARGET..."

# Fetch headers once
if ! command -v curl &>/dev/null; then
    echo "ERROR: curl not found" >&2; exit 2
fi

RAW_HEADERS=$(curl -sI -m 15 "$TARGET" 2>/dev/null | tr -d '\r')
if [ -z "$RAW_HEADERS" ]; then
    warn "No response from target (timeout or connection refused)"
    RAW_HEADERS=""
fi

# Parse headers into associative array (bash 4+)
declare -A HEADER_MAP
if [ -n "$RAW_HEADERS" ]; then
    while IFS= read -r line; do
        if printf '%s' "$line" | grep -qE '^[A-Za-z-]+:'; then
            name=$(printf '%s' "$line" | cut -d: -f1)
            value=$(printf '%s' "$line" | cut -d: -f2- | sed 's/^[[:space:]]*//')
            HEADER_MAP["${name,,}"]="$value"
        fi
    done <<< "$RAW_HEADERS"
fi

# Check each header and build results
RESULTS=()
FOUND_COUNT=0
for h in "${HEADERS[@]}"; do
    h_lower=$(printf '%s' "$h" | tr '[:upper:]' '[:lower:]')
    if [ -n "${HEADER_MAP[$h_lower]:-}" ]; then
        RESULTS+=("+|$h|${HEADER_MAP[$h_lower]}")
        ok "$h: ${HEADER_MAP[$h_lower]}"
        FOUND_COUNT=$((FOUND_COUNT + 1))
    else
        RESULTS+=("-|$h|<not found>")
        warn "$h: not found"
    fi
done

# Generate markdown report
TODAY=$(date +%F)
cat > "$REPORT" <<HEADER_EOF
# HTTP Security Header Check Report

**Target:** $TARGET
**Scope File:** $SCOPE
**Date:** $TODAY
**Module:** bbt-header-check
**Authorization:** Written permission required

## Summary

This report documents the presence/absence of security headers on the target host.
All findings should be verified manually before acting upon them.
**Headers Found:** $FOUND_COUNT / ${#HEADERS[@]}

## Header Check Results

| Header | Status | Value / Details |
|--------|--------|-----------------|
HEADER_EOF

# Add header rows
for r in "${RESULTS[@]}"; do
    IFS='|' read -r status hname hval <<< "$r"
    if [ "$status" = "+" ]; then
        printf '| %s | ✅ Found | %s |\n' "$hname" "$hval" >> "$REPORT"
    else
        printf '| %s | ❌ Missing | Recommended to implement |\n' "$hname" >> "$REPORT"
    fi
done

cat >> "$REPORT" <<'RECOMM_EOF'

## Detailed Findings

### Content-Security-Policy (CSP)
Prevents XSS and data injection attacks by specifying trusted content sources.

### Strict-Transport-Security (HSTS)
Forces HTTPS usage. Should include `preload` directive for maximum effectiveness.

### X-Frame-Options
Prevents clickjacking attacks. Set to `DENY` or `SAMEORIGIN`.

### X-Content-Type-Options
Prevents MIME-type sniffing. Set to `nosniff`.

### Referrer-Policy
Controls referrer information leakage. Recommended: `strict-origin-when-cross-origin`.

### Permissions-Policy
Controls browser features access (camera, microphone, geolocation, etc.).

### X-XSS-Protection
Enables XSS filter in older browsers (legacy, but harmless to include).

### Cache-Control / Pragma / Expires
Prevents sensitive page caching. Use `no-store, no-cache, must-revalidate` for sensitive pages.

## Recommendations

1. **Implement CSP** - Start with a restrictive policy and relax as needed
2. **Enable HSTS** - Include `preload` directive for maximum effectiveness
3. **Set X-Frame-Options** to `DENY` or `SAMEORIGIN`
4. **Enable X-Content-Type-Options: nosniff**
5. **Configure Referrer-Policy** to limit information leakage
6. **Set Permissions-Policy** to restrict browser features as needed

## Next Steps

- [ ] Review findings with team
- [ ] Implement missing headers
- [ ] Test in staging environment
- [ ] Document remediation
- [ ] Re-scan after fixes

---

*This report was generated automatically by bbt-header-check.*
*Always verify findings manually. Automated scans are leads, not definitive assessments.*
RECOMM_EOF

log "Report generated: $REPORT"
echo ""
echo "============================================"
echo "  Headers checked: ${#HEADERS[@]}"
echo "  Found: $FOUND_COUNT"
echo "  Missing: $((${#HEADERS[@]} - FOUND_COUNT))"
echo "============================================"