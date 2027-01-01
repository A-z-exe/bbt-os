#!/usr/bin/env python3
"""Build the unified BBT OS autonomous assessment report.

Reads <out>/findings.tsv (written by bbt-auto) and the raw artifacts under
<out>/ to produce <out>/report/report.md and <out>/report/findings.json.
"""
from __future__ import annotations

import argparse
import datetime
import json
import re
from pathlib import Path

SEV_ORDER = {"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4}
SEV_LABEL = {"critical": "CRITICAL", "high": "HIGH", "medium": "MEDIUM", "low": "LOW", "info": "INFO"}


def read_tsv(path: Path):
    rows = []
    if not path.exists():
        return rows
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not raw.strip():
            continue
        cols = raw.split("\t")
        while len(cols) < 8:
            cols.append("")
        rows.append(
            {
                "id": cols[0],
                "class": cols[1],
                "target": cols[2],
                "title": cols[3],
                "severity": cols[4].strip().lower() or "info",
                "status": cols[5].strip().upper() or "UNCONFIRMED",
                "evidence": cols[6],
                "remediation": cols[7],
            }
        )
    return rows


def evidence_urls(text: str) -> set[str]:
    """Return normalised http(s) URLs mentioned in an evidence string."""
    out = set()
    for raw in re.findall(r"https?://[^\s|,;)\]}]+", text or ""):
        out.add(raw.rstrip(".,;:`\"'"))
    return {u.rstrip("/") for u in out if u}


def correlate_confirmations(findings: list[dict]) -> list[dict]:
    """Merge bbt-exploit safe-PoC rows into the scanner finding they verify.

    A confirmed metrics check arrives as ``Confirmed PoC: <slug>-<n>-generic-poc``
    while the nuclei/engine row for the same URL is still UNCONFIRMED.  Merge
    them by URL so the report has one confirmed finding with a reproducible
    target instead of two competing entries.  Unconfirmed PoC placeholders for
    the same URL are folded in the same way.
    """
    primary: list[dict] = []
    pocs: list[dict] = []
    for f in findings:
        title = f.get("title", "")
        if title.startswith("Confirmed PoC:") or title.startswith("PoC not confirmed:"):
            pocs.append(f)
        else:
            primary.append(f)

    def find_match(urls: set[str], f: dict) -> dict | None:
        if not urls:
            return None
        for c in primary:
            if c is f:
                continue
            c_urls = evidence_urls(c.get("target", "")) | evidence_urls(c.get("evidence", ""))
            if urls & c_urls:
                return c
        return None

    for poc in pocs:
        urls = evidence_urls(poc.get("evidence", ""))
        match = find_match(urls, poc)
        if not match:
            continue
        if poc.get("title", "").startswith("Confirmed PoC:"):
            if match.get("status") != "CONFIRMED":
                match["status"] = "CONFIRMED"
                if SEV_ORDER.get(poc.get("severity", "info"), 9) < SEV_ORDER.get(match.get("severity", "info"), 9):
                    match["severity"] = poc.get("severity", "info")
                match["evidence"] = (
                    (match.get("evidence", "") + " | safe PoC: " + poc.get("evidence", "")).strip(" |")
                )
            else:
                match["evidence"] = (
                    (match.get("evidence", "") + " | safe PoC: " + poc.get("evidence", "")).strip(" |")
                )
            if poc.get("remediation") and not match.get("remediation"):
                match["remediation"] = poc["remediation"]
            # Keep the original finding; drop the synthetic PoC duplicate.
        else:
            if "PoC not confirmed" not in match.get("evidence", ""):
                match["evidence"] = (match.get("evidence", "") + " | PoC not confirmed").strip(" |")

    # Any PoC row that did not match an underlying scanner finding stays visible.
    matched_poc = set()
    for poc in pocs:
        if find_match(evidence_urls(poc.get("evidence", "")), poc):
            matched_poc.add(id(poc))
    kept_pocs = [p for p in pocs if id(p) not in matched_poc]
    return primary + kept_pocs


def read_text(path: Path, limit: int = 20000) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")[:limit]
    except OSError:
        return ""


def fence(text: str, lang: str = "") -> list[str]:
    return [f"```{lang}", text.rstrip(), "```"]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--mode", default="auto")
    ap.add_argument("--scope", default="")
    args = ap.parse_args()

    out = Path(args.out)
    report_dir = out / "report"
    report_dir.mkdir(parents=True, exist_ok=True)
    findings = read_tsv(out / "findings.tsv")
    findings = correlate_confirmations(findings)
    findings.sort(key=lambda f: (SEV_ORDER.get(f["severity"], 9), 0 if f["status"] == "CONFIRMED" else 1))

    counts = {}
    for f in findings:
        sev = f["severity"] if f["severity"] in SEV_LABEL else "info"
        counts.setdefault(sev, {"CONFIRMED": 0, "UNCONFIRMED": 0, "INFO": 0, "OTHER": 0})
        st = f["status"] if f["status"] in ("CONFIRMED", "UNCONFIRMED", "INFO") else "OTHER"
        counts[sev][st] += 1

    confirmed = [f for f in findings if f["status"] == "CONFIRMED"]
    potential = [f for f in findings if f["status"] != "CONFIRMED" and f["severity"] in ("critical", "high", "medium")]
    informational = [f for f in findings if f["status"] != "CONFIRMED" and f["severity"] not in ("critical", "high", "medium")]

    lines: list[str] = []
    now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    title_target = args.target if args.target != "local" else f"local host ({out})"
    lines += [
        f"# BBT OS autonomous assessment - {title_target}",
        "",
        "## Engagement",
        "",
        f"- **Target:** `{args.target}`",
        f"- **Target class:** `{args.mode}`",
        f"- **Scope file:** `{args.scope or 'n/a (local/APK assessment)'}`",
        f"- **Authorization:** confirmed by the operator for this run",
        f"- **Generated:** {now}",
        f"- **Run directory:** `{out}`",
        "",
        "## Executive summary",
        "",
    ]
    if findings:
        lines += [
            f"The autonomous chain recorded **{len(findings)}** finding(s), of which "
            f"**{len(confirmed)}** were actively **confirmed** by a safe proof-of-concept check.",
            "",
            "| Severity | Confirmed | Unconfirmed | Info |",
            "|----------|-----------|-------------|------|",
        ]
        for sev in ("critical", "high", "medium", "low", "info"):
            c = counts.get(sev)
            if not c:
                continue
            lines.append(
                f"| {SEV_LABEL[sev]} | {c['CONFIRMED']} | {c['UNCONFIRMED']} | {c['INFO'] + c['OTHER']} |"
            )
        lines.append("")
        if confirmed:
            top = confirmed[0]
            lines.append(
                f"**Top confirmed issue:** [{SEV_LABEL.get(top['severity'], 'INFO')}] {top['title']} "
                f"on `{top['target']}`"
            )
            lines.append("")
    else:
        lines += [
            "No findings were recorded. This does **not** prove the target is secure - "
            "review the raw tool output and extend the scan manually.",
            "",
        ]

    # Actionable confirmed findings first.
    lines += ["## Confirmed findings (safe PoC evidence)", ""]
    if confirmed:
        for i, f in enumerate(confirmed, 1):
            lines += [
                f"### C{i}. [{SEV_LABEL.get(f['severity'], 'INFO')}] {f['title']}",
                "",
                f"- **Target:** `{f['target']}`",
                f"- **Class:** `{f['class']}`",
                f"- **Status:** `{f['status']}`",
                f"- **Evidence:** {f['evidence'] or 'see artifacts'}",
                "- **Steps to reproduce:** rerun the matching probe with the same `--target`/`--scope` "
                "(see `agent/run.log` for the exact commands) and inspect the referenced evidence file.",
                f"- **Remediation:** {f['remediation'] or 'Apply the vendor fix and re-test.'}",
                "",
            ]
    else:
        lines += ["- No finding was actively confirmed in this run.", ""]

    lines += ["## High-signal potential findings", ""]
    if potential:
        lines += ["| ID | Severity | Class | Target | Finding | Evidence |", "|----|----------|-------|--------|---------|----------|"]
        for f in potential:
            ev = (f["evidence"] or "").replace("|", "/")[:160]
            lines.append(
                f"| {f['id']} | {SEV_LABEL.get(f['severity'], 'INFO')} | {f['class']} | "
                f"`{f['target'][:80]}` | {f['title'][:160]} | {ev} |"
            )
        lines += [
            "",
            "These are candidates from nuclei, the BBT engine, nmap service exposure or IoT probes. "
            "Manually confirm impact before submitting; automated signals alone are often rejected.",
            "",
        ]
    else:
        lines += ["- None recorded.", ""]

    lines += ["## Informational findings", ""]
    if informational:
        for f in informational[:120]:
            lines.append(
                f"- **{f['id']}** [{SEV_LABEL.get(f['severity'], 'INFO')}] {f['title']} - `{f['target']}` "
                f"({f['evidence'][:160]})"
            )
        if len(informational) > 120:
            lines.append(f"- ... and {len(informational) - 120} more (see findings.json)")
    else:
        lines += ["- None."]
    lines.append("")

    # Exploit phase report produced by bbt-exploit.
    expl = read_text(out / "exploit" / "report.md") or read_text(out / "reports" / "exploitation-report.md")
    if expl.strip():
        lines += ["## Exploitation phase report (bbt-exploit)", ""]
        lines += fence(expl.strip(), "markdown")
        lines.append("")

    # Recent public exploit intelligence (Exploit-DB RSS + CISA KEV).
    intel_md = read_text(out / "recon" / "intel-matches.md", 16000)
    if intel_md.strip():
        lines += ["## Recent public exploit intelligence", "", intel_md.strip(), ""]

    # Embedded engine report(s).
    for summary_dir in sorted((out / "engine").glob("*")) if (out / "engine").exists() else []:
        md = summary_dir / "SECURITY_REPORT.md"
        if md.is_file():
            body = read_text(md, 12000)
            lines += [f"## BBT engine report - {summary_dir.name}", ""]
            lines += fence(body.strip(), "markdown")
            lines.append("")

    # Audit report (bbt-audit).
    for audit_dir in sorted((out / "audit").glob("audit-*")) if (out / "audit").exists() else []:
        md = audit_dir / "report.md"
        if md.is_file():
            lines += [f"## Passive web audit - {audit_dir.name}", ""]
            lines += fence(read_text(md, 8000).strip(), "markdown")
            lines.append("")

    # Class-specific raw evidence snippets.
    lines += ["## Raw attack surface", ""]
    snippets = []
    if args.mode in ("network", "iot", "web"):
        snippets.append(("Open ports", out / "scan" / "open-ports.tsv", 120))
        snippets.append(("Live web URLs", out / "recon" / "live-urls.txt", 60))
        snippets.append(("Nuclei findings", out / "scan" / "nuclei.txt", 80))
        snippets.append(("Nmap target scan", out / "scan" / "nmap-target.txt", 80))
        snippets.append(("Nmap range scan", out / "scan" / "nmap-range.txt", 80))
        snippets.append(("Recent CVE nuclei hits", out / "scan" / "nuclei-intel.txt", 60))
    if args.mode == "system":
        snippets.append(("Listening services", out / "evidence-system" / "listening.txt", 80))
        snippets.append(("SUID binaries", out / "evidence-system" / "suid.txt", 80))
        snippets.append(("Capabilities", out / "evidence-system" / "capabilities.txt", 40))
        snippets.append(("Sudo rights", out / "evidence-system" / "sudo.txt", 40))
    if args.mode == "android":
        snippets.append(("APK endpoints", out / "scan" / "android" / "endpoints.txt", 60))
        snippets.append(("APK secret candidates", out / "scan" / "android" / "secrets.txt", 40))
    for label, path, limit in snippets:
        body = read_text(path, 8000)
        if body.strip():
            lines += [f"### {label} (`{path.relative_to(out)}`)", ""]
            lines += fence("\n".join(body.splitlines()[:limit]), "")
            lines.append("")

    # Artifact list.
    lines += ["## Artifacts", ""]
    for p in sorted(out.rglob("*")):
        if p.is_file() and "report" not in p.relative_to(out).parts and p.name not in (".findings-seen",):
            rel = p.relative_to(out)
            lines.append(f"- `{rel}` ({p.stat().st_size} bytes)")
    lines.append("")

    lines += [
        "## Reporting checklist",
        "",
        "- Confirm every candidate manually and reproduce it with the recorded command.",
        "- Stay inside the program's published scope and disclosure policy.",
        "- Never exfiltrate unrelated data; for RCE/injection document access potential only.",
        "- Attach request/response pairs, impact and a minimal reproduction from `exploit/evidence/`.",
        "- Use `bbt-bounty check <report.md>` before submitting.",
        "",
        "---",
        "_Generated by BBT OS bbt-auto. Automated results are triage input, not a substitute for manual validation._",
        "",
    ]

    report_path = report_dir / "report.md"
    report_path.write_text("\n".join(lines), encoding="utf-8")
    (report_dir / "findings.json").write_text(
        json.dumps(
            {
                "target": args.target,
                "mode": args.mode,
                "scope": args.scope,
                "generated_at": datetime.datetime.now().isoformat(),
                "counts": counts,
                "findings": findings,
            },
            indent=2,
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )
    print(report_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
