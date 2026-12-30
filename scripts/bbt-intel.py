#!/usr/bin/env python3
"""bbt-intel - recent vulnerability intelligence for BBT OS.

Pulls newly published exploits from Exploit-DB (RSS) and the CISA Known
Exploited Vulnerabilities (KEV) catalog, keeps a local cache, and matches the
target fingerprints collected by bbt-auto / httpx / whatweb / nmap against
them. Matches become candidate findings in bbt-auto and the matched CVE IDs
are tested with nuclei (safe templates) when available.

Exploit-DB entries are metadata only. bbt-intel never downloads or runs
weaponised exploit code; it points the scanner at the right version checks.

Usage:
  bbt-intel sync [--no-enrich] [--quiet]
  bbt-intel status
  bbt-intel list [--feed edb|kev|all] [--since 30d] [--type webapps]
                 [--search TEXT] [--cve CVE-YYYY-NNNN] [--limit N] [--json]
  bbt-intel show <EDB-ID | CVE-YYYY-NNNN>
  bbt-intel match [--tech "php 7.4, apache 2.4.49"]... [--tech-file FILE]...
                  [--kev-days N] [--limit N] [--format text|json|tsv|markdown]
                  [--write-md FILE]
"""
from __future__ import annotations

import argparse
import concurrent.futures
import datetime as dt
import email.utils
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

VERSION = "1.1"
EDB_RSS = "https://www.exploit-db.com/rss.xml"
KEV_URL = "https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json"
USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64) bbt-intel/%s (+https://github.com/A-z-exe/bbt-os)" % VERSION

CACHE_DIR = Path(os.environ.get("BBT_INTEL_DIR") or (Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "bbt-intel"))
CATALOG = CACHE_DIR / "catalog.json"
STATE = CACHE_DIR / "state.json"
# Uppercase CVE IDs only, not embedded in repo slugs (php-cve-...) and not
# followed by lowercase letters; concatenated lists (CVE-...CVE-...) still match.
CVE_RE = re.compile(r"(?<![A-Za-z0-9-])CVE-\d{4}-\d{4,7}(?![0-9a-z])")

# Words that appear in almost every advisory title and would match any target.
STOP_TOKENS = {
    "the", "and", "for", "with", "from", "via", "allows", "allow", "allowing", "leads", "lead",
    "remote", "local", "webapps", "web", "app", "apps", "application", "software", "service",
    "server", "servers", "system", "systems", "platform", "product", "products", "multiple",
    "code", "execution", "command", "injection", "sql", "sqli", "xss", "csrf", "ssrf", "lfi",
    "rfi", "rce", "dos", "authenticated", "unauthenticated", "authentication", "authorization",
    "default", "credentials", "credential", "password", "passwords", "firmware", "version",
    "versions", "latest", "before", "after", "buffer", "overflow", "denial", "privilege",
    "escalation", "bypass", "disclosure", "information", "arbitrary", "file", "files", "upload",
    "download", "read", "write", "delete", "cross", "site", "scripting", "request", "forgery",
    "improper", "access", "control", "path", "traversal", "open", "redirect", "xml", "external",
    "entity", "insecure", "deserialization", "free", "memory", "corruption", "type", "confusion",
    "race", "condition", "account", "takeover", "directory", "listing", "sensitive", "exposure",
    "hardcoded", "backdoor", "shell", "inclusion", "validation", "missing", "broken", "weak",
    "reset", "token", "session", "management", "enumeration", "user", "users", "admin", "panel",
    "login", "exploit", "poc", "proof", "concept", "vulnerability", "vulnerabilities", "security",
    "advisory", "exploits", "database", "management", "content", "control", "continuous",
    "testing", "tools", "tool", "suite", "software", "framework", "library", "module", "plugin",
    "theme", "extension", "component", "interface", "dashboard", "portal", "console", "client",
    "agent", "bridge", "gateway", "proxy", "router", "gateway", "cms", "erp", "crm", "api",
    "report", "reports", "viewer", "editor", "builder", "manager", "management", "engine",
    "storage", "backup", "sync", "syncrify", "open", "source", "enterprise", "community",
    "professional", "standard", "ultimate", "plus", "pro", "lite", "cloud", "online", "mobile",
    "desktop", "network", "networking", "wireless", "hardware", "device", "devices", "iot",
    "camera", "cameras", "firmware", "driver", "drivers", "kernel", "root", "admin", "guest",
    "config", "configuration", "settings", "data", "process", "processing", "run", "running",
    "call", "calls", "function", "method", "class", "object", "string", "input", "output",
    "parameter", "parameters", "url", "uri", "http", "https", "html", "javascript", "js", "php",
    "python", "java", "node", "nodejs", "windows", "linux", "unix", "macos", "android", "ios",
    "page", "pages", "builder", "cache", "warmer", "full", "seo", "form", "forms", "slider",
    "gallery", "portfolio", "elementor", "divi", "woocommerce", "shop", "store", "ecommerce",
    "website", "site", "hosting", "frontend", "backend", "wordpress", "drupal", "joomla",
    "apache", "nginx", "oracle", "microsoft", "apple", "google", "cisco", "vmware", "sp",
    "wp", "cpanel", "plesk", "firmware", "router", "review", "comments", "newsletter",
    "membership", "booking", "calendar", "event", "events", "ticket", "support", "helpdesk",
}
# Short but meaningful product tokens we want to keep despite the length rule.
SHORT_ALLOW = {"php", "sql", "ios", "api", "cms", "crm", "erp", "rce", "xss", "ad", "vm", "os",
               "db", "ai", "mcp", "ssh", "ftp", "smtp", "dns", "vpn", "adc", "waf", "kvm", "nas"}


def now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def log(msg: str, quiet: bool = False) -> None:
    if not quiet:
        print(f"[*] {msg}", file=sys.stderr)


def http_get(url: str, timeout: int = 25, retries: int = 2) -> bytes:
    last = None
    for attempt in range(retries + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "*/*"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.read()
        except Exception as exc:  # noqa: BLE001
            last = exc
            if attempt < retries:
                time.sleep(1.5 * (attempt + 1))
    raise RuntimeError(f"GET {url} failed: {last}")


def load_catalog() -> dict:
    try:
        data = json.loads(CATALOG.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        data = {}
    data.setdefault("edb", {})
    data.setdefault("kev", [])
    data.setdefault("meta", {})
    return data


def save_catalog(data: dict) -> None:
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    tmp = CATALOG.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    tmp.replace(CATALOG)


def enrich_edb(entry: dict) -> None:
    """Fetch the Exploit-DB page once to collect CVE IDs and the description."""
    if entry.get("cves") and entry.get("description"):
        return
    try:
        page = http_get(entry["url"], timeout=20, retries=1).decode("utf-8", "replace")
    except Exception:  # noqa: BLE001
        return
    cves = sorted({c.upper() for c in CVE_RE.findall(page)})
    desc = ""
    m = re.search(r'<meta\s+name=["\']description["\']\s+content=["\']([^"\']+)', page, re.I)
    if m:
        desc = html.unescape(m.group(1)).strip()
    entry["cves"] = cves
    entry["description"] = desc[:600]
    entry["enriched"] = now_iso()


def parse_edb_rss(xml_bytes: bytes) -> list[dict]:
    root = ET.fromstring(xml_bytes)
    items = []
    for it in root.findall("./channel/item"):
        title = (it.findtext("title") or "").strip()
        link = (it.findtext("link") or "").strip()
        pub = (it.findtext("pubDate") or "").strip()
        desc = (it.findtext("description") or "").strip()
        m = re.match(r"^\[([^\]]+)\]\s*(.*)$", title)
        kind = (m.group(1) if m else "unknown").lower()
        clean_title = m.group(2) if m else title
        date = ""
        if pub:
            try:
                date = email.utils.parsedate_to_datetime(pub).date().isoformat()
            except Exception:  # noqa: BLE001
                date = ""
        eid = ""
        mm = re.search(r"/exploits/(\d+)", link)
        if mm:
            eid = mm.group(1)
        if not eid:
            continue
        items.append({
            "id": eid, "title": clean_title, "full_title": title, "type": kind,
            "date": date, "url": link, "description": desc, "cves": [],
        })
    return items


def sync(quiet: bool = False, enrich: bool = True) -> int:
    data = load_catalog()
    meta = data["meta"]
    changed = 0

    # Cache schema migrations: older entries were enriched with a looser CVE
    # regex (picked up IDs from repo slugs); drop those fields to re-enrich.
    if int(meta.get("schema", 1)) < 2:
        for old in data["edb"].values():
            old.pop("cves", None)
            old.pop("enriched", None)
        meta["schema"] = 2

    # --- Exploit-DB RSS -----------------------------------------------------
    log("fetching Exploit-DB RSS", quiet)
    try:
        items = parse_edb_rss(http_get(EDB_RSS, timeout=30))
    except Exception as exc:  # noqa: BLE001
        print(f"[!] Exploit-DB sync failed: {exc}", file=sys.stderr)
        items = []
    new_entries = []
    for item in items:
        old = data["edb"].get(item["id"])
        if old is None:
            item["description"] = ""
            data["edb"][item["id"]] = item
            new_entries.append(item)
            changed += 1
        else:
            # Refresh volatile fields but keep enriched CVE/description data.
            for key in ("title", "full_title", "type", "date", "url"):
                old[key] = item[key]
            if not old.get("description") and item.get("description"):
                old["description"] = item["description"]
            if not old.get("enriched"):
                new_entries.append(old)
    if enrich and new_entries:
        log(f"enriching {len(new_entries)} new Exploit-DB entries (CVE/description)", quiet)
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(enrich_edb, new_entries))
        # persist partial progress even if we crash later
        data["meta"]["edb_synced"] = now_iso()
        save_catalog(data)
    meta["edb_synced"] = now_iso()
    meta["edb_count"] = len(data["edb"])

    # --- CISA KEV -----------------------------------------------------------
    log("fetching CISA KEV catalog", quiet)
    try:
        kev = json.loads(http_get(KEV_URL, timeout=45).decode("utf-8", "replace"))
        fields = ("cveID", "vendorProject", "product", "vulnerabilityName", "dateAdded",
                  "shortDescription", "requiredAction", "knownRansomwareCampaignUse", "cwes", "notes")
        entries = [{k: v.get(k, "") for k in fields} for v in kev.get("vulnerabilities", [])]
        if entries:
            data["kev"] = entries
            meta["kev_catalog"] = kev.get("catalogVersion", "")
            meta["kev_released"] = kev.get("dateReleased", "")
            meta["kev_synced"] = now_iso()
            meta["kev_count"] = len(entries)
            changed += len(entries)
    except Exception as exc:  # noqa: BLE001
        print(f"[!] KEV sync failed: {exc}", file=sys.stderr)

    meta["last_sync"] = now_iso()
    save_catalog(data)
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps({"last_sync": meta["last_sync"]}), encoding="utf-8")
    if not quiet:
        print(f"[+] Exploit-DB entries: {len(data['edb'])}  KEV entries: {len(data['kev'])}  "
              f"new this sync: {changed}")
    return 0 if items or data["kev"] else 1


def parse_since(value: str | None) -> dt.date | None:
    if not value:
        return None
    m = re.match(r"^(\d+)\s*([dwm])$", value.strip().lower())
    if m:
        days = {"d": 1, "w": 7, "m": 30}[m.group(2)] * int(m.group(1))
        return dt.date.today() - dt.timedelta(days=days)
    try:
        return dt.date.fromisoformat(value.strip())
    except ValueError:
        raise SystemExit(f"invalid --since value: {value} (use 30d, 4w, 6m or YYYY-MM-DD)")


def _neg_date(d: str) -> str:
    # Sort key that reverses ISO dates without reversing the whole tuple.
    return "".join(chr(0x10FFFF - ord(c)) for c in d)


def cmd_list(args: argparse.Namespace) -> int:
    data = load_catalog()
    since = parse_since(args.since)
    feed = args.feed
    rows: list[dict] = []
    if feed in ("edb", "all"):
        for e in data["edb"].values():
            if since and e.get("date") and dt.date.fromisoformat(e["date"]) < since:
                continue
            if args.type and e.get("type") != args.type.lower():
                continue
            if args.search and args.search.lower() not in e.get("full_title", "").lower():
                continue
            if args.cve and args.cve.upper() not in [c.upper() for c in e.get("cves", [])]:
                continue
            rows.append({"feed": "edb", "date": e.get("date", ""), "type": e.get("type", ""),
                         "id": f"EDB-{e['id']}", "title": e.get("full_title") or e.get("title", ""),
                         "cve": ",".join(e.get("cves", [])), "url": e.get("url", "")})
    if feed in ("kev", "all"):
        for k in data["kev"]:
            if since and k.get("dateAdded") and dt.date.fromisoformat(k["dateAdded"]) < since:
                continue
            if args.type:
                continue
            blob = " ".join(str(k.get(x, "")) for x in ("vendorProject", "product", "vulnerabilityName", "shortDescription"))
            if args.search and args.search.lower() not in blob.lower():
                continue
            if args.cve and args.cve.upper() != k.get("cveID", "").upper():
                continue
            rows.append({"feed": "kev", "date": k.get("dateAdded", ""), "type": "kev",
                         "id": k.get("cveID", ""),
                         "title": f"{k.get('vendorProject','')} {k.get('product','')}: {k.get('vulnerabilityName','')}",
                         "cve": k.get("cveID", ""),
                         "url": f"https://www.cisa.gov/known-exploited-vulnerabilities-catalog"})
    rows.sort(key=lambda r: (r["date"] or "", r["id"]), reverse=True)
    if args.limit:
        rows = rows[: args.limit]
    if args.json:
        print(json.dumps(rows, ensure_ascii=False, indent=2))
        return 0
    if not rows:
        total = len(data["edb"]) + len(data["kev"])
        if not total:
            print("intel catalog is empty - run 'bbt-intel sync' first")
        else:
            print(f"no entries in this window ({total} in catalog) - widen --since or drop the filters")
        return 0
    for r in rows:
        print(f"{r['date']:<10}  {r['feed']:<3}  {r['id']:<22}  {r['title'][:100]}")
        if r["cve"] and r["feed"] == "edb":
            print(f"{'':<10}  {'':<3}  {'':<22}  CVEs: {r['cve']}")
    return 0


def cmd_show(args: argparse.Namespace) -> int:
    data = load_catalog()
    q = args.query.strip()
    if q.upper().startswith("CVE-"):
        hits = [k for k in data["kev"] if k.get("cveID", "").upper() == q.upper()]
        edb_hits = [e for e in data["edb"].values() if q.upper() in [c.upper() for c in e.get("cves", [])]]
        for k in hits:
            print(f"{k['cveID']}  [CISA KEV]  added {k.get('dateAdded')}  "
                  f"ransomware={k.get('knownRansomwareCampaignUse', 'Unknown')}")
            print(f"  Vendor/Product : {k.get('vendorProject')} / {k.get('product')}")
            print(f"  Vulnerability  : {k.get('vulnerabilityName')}")
            print(f"  Description    : {k.get('shortDescription')}")
            print(f"  Required action: {k.get('requiredAction')}")
            print()
        for e in sorted(edb_hits, key=lambda x: x.get("date", ""), reverse=True):
            print(f"EDB-{e['id']}  {e.get('date')}  [{e.get('type')}]  {e.get('title')}")
            print(f"  URL: {e.get('url')}")
            print()
        if not hits and not edb_hits:
            print(f"no catalog entry for {q}")
        return 0
    eid = re.sub(r"^(?:EDB-|exploit-?)", "", q, flags=re.I)
    e = data["edb"].get(eid)
    if not e:
        print(f"EDB-{eid} not in the local catalog (only the most recent 50 entries are pulled; "
              f"open {q} as a URL if needed)")
        return 1
    if not e.get("description") and not e.get("cves"):
        enrich_edb(e)
        save_catalog(data)
    print(f"EDB-{e['id']}  [{e.get('type')}]  {e.get('date')}")
    print(f"  Title : {e.get('full_title')}")
    print(f"  URL   : {e.get('url')}")
    print(f"  CVEs  : {', '.join(e.get('cves', [])) or 'n/a'}")
    print(f"  Desc  : {e.get('description') or e.get('description')}")
    print("  Note  : metadata only - bbt-intel does not run exploit code from Exploit-DB.")
    return 0


def strip_versions(text: str) -> str:
    text = re.sub(r"\bv?\d+(?:\.\d+)+[a-z0-9]*\b", " ", text, flags=re.I)
    text = re.sub(r"\b(?:before|through|prior to)\s+\d[\w.]*", " ", text, flags=re.I)
    return text


def tokens(text: str) -> list[str]:
    text = strip_versions(text)
    out: list[str] = []
    seen: set[str] = set()
    for w in re.findall(r"[A-Za-z][A-Za-z0-9]*(?:[-_][A-Za-z0-9]+)*", text):
        lw = w.lower().strip("-_")
        if lw in seen or not lw:
            continue
        if lw in STOP_TOKENS:
            continue
        if len(lw) < 3:
            continue
        if len(lw) == 3 and lw not in SHORT_ALLOW and not w.isupper():
            continue
        seen.add(lw)
        out.append(lw)
    return out


def edb_product_text(entry: dict) -> str:
    title = entry.get("title", "")
    left = re.split(r"\s+-\s+", title, maxsplit=1)[0]
    left = re.sub(r"['\"`].*?['\"`]", " ", left)
    left = re.sub(r"\([^)]*\)", " ", left)
    return left.strip()


def split_tech_fingerprint(text: str) -> tuple[str, list[str]]:
    """Return (normalized haystack, list of lowercased candidate tokens)."""
    hay = " " + re.sub(r"\s+", " ", text.lower()) + " "
    return hay, re.findall(r"[a-z][a-z0-9]*(?:[-_][a-z0-9]+)*", hay)


def has_token(hay: str, tok: str) -> bool:
    return re.search(rf"(?<![a-z0-9]){re.escape(tok)}(?![a-z0-9])", hay) is not None


def severity_for_edb(entry: dict) -> str:
    t = entry.get("full_title", "").lower()
    if any(k in t for k in ("remote code execution", "command execution", "command injection",
                            "unauthenticated", "deserialization", "authentication bypass",
                            "account takeover", "privilege escalation")):
        return "high"
    if entry.get("type") in ("webapps", "remote"):
        return "medium"
    return "low"


GENERIC_MATCH_TOKENS = {"apache", "nginx", "php", "wordpress", "drupal", "joomla", "linux",
                        "windows", "oracle", "microsoft", "apple", "google", "cisco", "vmware"}


def cmd_match(args: argparse.Namespace) -> int:
    chunks: list[str] = []
    for value in args.tech or []:
        chunks.append(value)
    for path in args.tech_file or []:
        try:
            chunks.append(Path(path).read_text(encoding="utf-8", errors="replace")[:400000])
        except OSError as exc:
            print(f"[!] cannot read {path}: {exc}", file=sys.stderr)
    fingerprint = "\n".join(chunks)
    if not fingerprint.strip():
        print("[!] no fingerprint text supplied (use --tech or --tech-file)", file=sys.stderr)
        return 2
    hay, _ = split_tech_fingerprint(fingerprint)
    data = load_catalog()
    if not data["edb"] and not data["kev"]:
        print("[!] intel catalog is empty; run 'bbt-intel sync' first", file=sys.stderr)
        return 1

    matches: list[dict] = []
    kev_cves = {k.get("cveID", "").upper(): k for k in data["kev"] if k.get("cveID")}
    cutoff = dt.date.today() - dt.timedelta(days=args.kev_days) if args.kev_days else None

    # --- Exploit-DB ---------------------------------------------------------
    for e in sorted(data["edb"].values(), key=lambda x: x.get("date", ""), reverse=True):
        if args.since:
            since = parse_since(args.since)
            if since and e.get("date") and dt.date.fromisoformat(e["date"]) < since:
                continue
        prod = edb_product_text(e)
        toks = tokens(prod)
        if not toks:
            continue
        matched = [t for t in toks if has_token(hay, t)]
        if not matched:
            continue
        # A single generic vendor token ("apache", "php") is weak evidence;
        # require at least one non-generic token unless the title is purely that product.
        strong = [t for t in matched if t not in GENERIC_MATCH_TOKENS]
        if not strong and len(toks) > 1:
            continue
        phrase = " ".join(toks)
        confidence = "high" if (phrase and has_token(hay, phrase)) or len(strong) >= 2 else "medium"
        sev = severity_for_edb(e)
        cves = e.get("cves", [])
        if any(c.upper() in kev_cves for c in cves):
            sev = "high" if sev != "high" else "critical"
        matches.append({
            "source": "Exploit-DB", "id": f"EDB-{e['id']}", "title": e.get("title", ""),
            "date": e.get("date", ""), "type": e.get("type", ""), "url": e.get("url", ""),
            "cves": cves, "severity": sev, "confidence": confidence,
            "matched_on": ", ".join(sorted(set(matched))),
            "evidence": f"target fingerprint matches '{', '.join(sorted(set(matched)))}' for "
                        f"Exploit-DB {e['id']} ({e.get('date')}): {e.get('title')}",
            "remediation": "Identify the exact product version from the fingerprint, check the vendor "
                           "advisory fixed release and test non-destructively with a safe version check "
                           "before reporting.",
        })

    # --- CISA KEV -----------------------------------------------------------
    for k in data["kev"]:
        if cutoff and k.get("dateAdded"):
            try:
                if dt.date.fromisoformat(k["dateAdded"]) < cutoff:
                    continue
            except ValueError:
                pass
        product = k.get("product", "")
        if product.strip().lower() in ("", "multiple products", "multiple", "n/a"):
            continue
        ptoks = tokens(product)
        vtoks = tokens(k.get("vendorProject", ""))
        if not ptoks:
            continue
        prod_phrase = " ".join(ptoks)
        vendor_phrase = " ".join(vtoks)
        full_phrase = " ".join(vtoks + ptoks)
        if full_phrase and has_token(hay, full_phrase):
            confidence, matched = "high", sorted(set(vtoks + ptoks))
        elif prod_phrase and has_token(hay, prod_phrase):
            confidence, matched = "high", list(ptoks)
        else:
            # At least one distinctive product token (>=4 chars, non-generic).
            strong_prod = [t for t in ptoks if len(t) >= 4 and t not in GENERIC_MATCH_TOKENS and has_token(hay, t)]
            if strong_prod:
                confidence, matched = "medium", strong_prod
            else:
                # Vendor-only hit is weak: kept only for --include-low.
                strong_vend = [t for t in vtoks if len(t) >= 5 and t not in GENERIC_MATCH_TOKENS and has_token(hay, t)]
                if not strong_vend:
                    continue
                confidence, matched = "low", strong_vend
        matches.append({
            "source": "CISA KEV", "id": k.get("cveID", ""),
            "title": f"{k.get('vendorProject', '')} {product}: {k.get('vulnerabilityName', '')}".strip(),
            "date": k.get("dateAdded", ""), "type": "kev",
            "url": "https://www.cisa.gov/known-exploited-vulnerabilities-catalog",
            "cves": [k.get("cveID", "")], "severity": "high", "confidence": confidence,
            "matched_on": ", ".join(sorted(set(matched))),
            "evidence": f"target fingerprint matches '{', '.join(sorted(set(matched)))}' for KEV "
                        f"{k.get('cveID')} added {k.get('dateAdded')}: "
                        f"{k.get('vendorProject')} {product} - {k.get('vulnerabilityName')}",
            "remediation": (k.get("requiredAction") or "Apply the vendor fix immediately.")[:400],
        })

    if not args.include_low:
        matches = [m for m in matches if m["confidence"] != "low"]
    # De-duplicate by (source, id) max confidence; sort by confidence + severity + date.
    conf_rank = {"high": 0, "medium": 1, "low": 2}
    sev_rank = {"critical": 0, "high": 1, "medium": 2, "low": 3}
    best: dict[tuple[str, str], dict] = {}
    for m in matches:
        key = (m["source"], m["id"])
        if key not in best or conf_rank[m["confidence"]] < conf_rank[best[key]["confidence"]]:
            best[key] = m
    # Sort by confidence, then severity, then newest date first within a group.
    result = sorted(best.values(), key=lambda m: (conf_rank[m["confidence"]], sev_rank.get(m["severity"], 9),
                                                  m["date"]), reverse=False)
    result.sort(key=lambda m: (conf_rank[m["confidence"]], sev_rank.get(m["severity"], 9), _neg_date(m["date"])))
    if args.limit:
        result = result[: args.limit]
    cves = sorted({c.upper() for m in result for c in m["cves"] if c})
    payload = {"generated": now_iso(), "fingerprint_chars": len(fingerprint),
               "matches": result, "cves": cves}

    if args.write_md:
        Path(args.write_md).write_text(render_markdown(result), encoding="utf-8")

    fmt = args.format
    if fmt == "json":
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    elif fmt == "tsv":
        for m in result:
            cols = [m["severity"], f"Intel ({m['source']}): {m['title']}", m["evidence"], m["remediation"],
                    ",".join(m["cves"])]
            print("\t".join(str(c).replace("\t", " ").replace("\n", " ")[:500] for c in cols))
    elif fmt == "markdown":
        print(render_markdown(result))
    else:
        if not result:
            print("no recent public-exploit intelligence matches this fingerprint")
        for m in result:
            cves_txt = f" [{','.join(m['cves'])}]" if m["cves"] else ""
            print(f"[{m['severity'].upper():<8}] {m['source']} {m['id']} ({m['date']}) "
                  f"confidence={m['confidence']} matched='{m['matched_on']}'{cves_txt}")
            print(f"    {m['title']}")
            print(f"    {m['url']}")
    return 0


def render_markdown(result: list[dict]) -> str:
    out = ["### Recent exploit intelligence (Exploit-DB RSS + CISA KEV)", ""]
    if not result:
        out += ["No recent public exploit or KEV entry matched the collected fingerprints.", ""]
        return "\n".join(out)
    out += [
        "| Severity | Confidence | Source | Date | Match | CVE | Reference |",
        "|----------|------------|--------|------|-------|-----|-----------|",
    ]
    for m in result:
        title = m["title"].replace("|", "/")[:140]
        cves = ", ".join(m["cves"]) or "-"
        out.append(
            f"| {m['severity'].upper()} | {m['confidence']} | {m['source']} {m['id']} | {m['date']} | "
            f"{title} (matched: {m['matched_on']}) | {cves} | {m['url']} |"
        )
    out += ["",
            "These matches are **candidates** derived from fingerprint similarity. They become",
            "confirmed only when a version-specific check (for example the matched nuclei CVE",
            "template or a manual PoC) reproduces the issue on the target.", ""]
    return "\n".join(out)


def cmd_status(_args: argparse.Namespace) -> int:
    data = load_catalog()
    meta = data.get("meta", {})
    print(f"cache dir        : {CACHE_DIR}")
    print(f"catalog          : {'present' if CATALOG.exists() else 'missing'}")
    print(f"Exploit-DB items : {len(data.get('edb', {}))}  synced: {meta.get('edb_synced', 'never')}")
    print(f"KEV items        : {len(data.get('kev', []))}  synced: {meta.get('kev_synced', 'never')} "
          f"(catalog {meta.get('kev_catalog', '?')})")
    print(f"last sync        : {meta.get('last_sync', 'never')}")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="bbt-intel", description="Recent exploit intelligence for BBT OS")
    ap.add_argument("--version", action="version", version=f"bbt-intel {VERSION}")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("sync", help="fetch Exploit-DB RSS and CISA KEV")
    p.add_argument("--no-enrich", action="store_true", help="do not fetch Exploit-DB pages for CVE IDs")
    p.add_argument("--quiet", "-q", action="store_true")
    p.set_defaults(func=lambda a: sync(a.quiet, not a.no_enrich))

    p = sub.add_parser("status", help="show cache state")
    p.set_defaults(func=cmd_status)

    p = sub.add_parser("list", help="list recent entries")
    p.add_argument("--feed", choices=["edb", "kev", "all"], default="all")
    p.add_argument("--since", default="90d", help="30d, 4w, 6m or YYYY-MM-DD (default 90d)")
    p.add_argument("--type", help="Exploit-DB type: remote, webapps, local, dos, hardware")
    p.add_argument("--search", help="substring filter")
    p.add_argument("--cve", help="CVE ID filter")
    p.add_argument("--limit", type=int, default=40)
    p.add_argument("--json", action="store_true")
    p.set_defaults(func=cmd_list)

    p = sub.add_parser("show", help="show details for an EDB ID or CVE")
    p.add_argument("query")
    p.set_defaults(func=cmd_show)

    p = sub.add_parser("match", help="match target fingerprints against the catalog")
    p.add_argument("--tech", action="append", help="fingerprint text, e.g. \"PHP 7.4, Apache 2.4.49\"")
    p.add_argument("--tech-file", action="append", help="file with httpx/whatweb/nmap output")
    p.add_argument("--since", default="", help="only Exploit-DB entries newer than 30d/4w/YYYY-MM-DD")
    p.add_argument("--kev-days", type=int, default=120, help="only KEV entries added in the last N days (0=all)")
    p.add_argument("--limit", type=int, default=25)
    p.add_argument("--include-low", action="store_true", help="also keep weak vendor-only KEV matches")
    p.add_argument("--format", choices=["text", "json", "tsv", "markdown"], default="text")
    p.add_argument("--write-md", help="also write the markdown table to this file")
    p.set_defaults(func=cmd_match)

    args = ap.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
