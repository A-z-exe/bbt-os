#!/usr/bin/env python3
"""Generate a Markdown bug-bounty report from a bbt-autohunt run."""
import argparse
from pathlib import Path


def read(p: Path) -> str:
    try:
        return p.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return ""


def scan_lines(out: Path, sub: str) -> list[str]:
    p = out / sub
    if not p.exists():
        return []
    return [l for l in p.read_text(errors="replace").splitlines() if l.strip()]


def severity_color(sev: str) -> str:
    s = sev.lower().strip()
    if s in ("critical", "info"):
        return s.upper()
    if s == "high":
        return "HIGH"
    if s == "medium":
        return "MEDIUM"
    return "LOW"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    out = Path(args.out)
    report = out / "report"
    report.mkdir(parents=True, exist_ok=True)

    alive = scan_lines(out, "recon/alive.txt")
    nuclei = scan_lines(out, "scan/nuclei.txt")
    dalfox = scan_lines(out, "scan/dalfox.txt")
    nikto_raw = scan_lines(out, "scan/nikto.txt")
    ffuf_json = read(out / "scan/ffuf.json")
    commix = scan_lines(out, "scan/commix.txt")

    # Extract structured nuclei findings (JSON-like or TSV-like rows).
    critical = [
        line for line in nuclei
        if any(k in line.lower() for k in ("critical", "high", "medium"))
    ]
    info_findings = [
        line for line in nuclei
        if not any(k in line.lower() for k in ("critical", "high", "medium", "low"))
    ]

    lines = [
        f"# Bug bounty report — {args.target}",
        "",
        "## Scope and authorization",
        f"- Target: `{args.target}`",
        "- Testing must stay inside the program's published scope.",
        "",
        "## Summary",
        f"- Live hosts discovered: {len(alive)}",
        f"- Nuclei findings: {len(nuclei)}",
        f"- Potential XSS (dalfox): {len(dalfox)}",
        f"- Nikto issues: {len([l for l in nikto_raw if l.startswith('+')])}",
        f"- Directory hits (ffuf): {len(ffuf_json) // 20 if ffuf_json else 0}",
        f"- Command injection candidates (commix): {len(commix)}",
        f"- Medium/high/critical nuclei findings: {len(critical)}",
        "",
        "## Discovered hosts",
    ]
    lines += [f"- `{host}`" for host in alive[:100]] or ["- none"]
    lines += ["", "## High-signal findings", ""]
    lines += [f"- {item}" for item in critical[:50]] or ["- none automatically classified; review raw nuclei output."]
    lines += ["", "## XSS candidates", ""]
    lines += [f"- {item}" for item in dalfox[:50]] or ["- none"]
    lines += ["", "## Command injection candidates", ""]
    lines += [f"- {item}" for item in commix[:20]] or ["- none"]
    lines += ["", "## Info-level nuclei findings (manual review)", ""]
    lines += [f"- {item}" for item in info_findings[:30]] or ["- none"]
    lines += [
        "",
        "## Exploitation phase",
        "",
        "### Verification status",
        "",
        read(out / "exploit/exploitation-report.md")
        or "- see below for manual verification guidance",
        "",
        "## Attack chain / PoC guidance",
        "",
        read(out / "exploit/poc-hints.md") or "- see raw tool output",
        "",
        "## Raw evidence",
        "",
        "- `recon/target.txt`, `recon/scope.txt`, `recon/hosts.txt`, `recon/alive.txt`",
        "- `scan/nuclei.txt`, `scan/dalfox.txt`, `scan/nikto.txt`, `scan/ffuf.json`, `scan/commix.txt`",
        "- `scan/whatweb_*.txt`, `scan/sslscan_*.txt`",
        "- `exploit/evidence/` — per-finding request/response pairs and verification results",
        "",
        "## Remediation",
        "",
        "- Confirm each finding manually before submission.",
        "- Include request/response pairs, impact, and step-by-step reproduction.",
        "- Follow the platform's disclosure policy; do not access unrelated data.",
        "- For confirmed RCE/injection: document data-access potential without exfiltrating.",
    ]
    path = report / "report.md"
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(path)


if __name__ == "__main__":
    main()
