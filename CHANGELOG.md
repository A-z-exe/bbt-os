# Changelog

All notable changes to BBT OS are documented in this file.

## 2.8.3

### Added — bbt-credtest: scope-gated web login form password test
- New `scripts/bbt-credtest.sh` wraps thc-hydra's `http-post-form` /
  `https-post-form` module behind the same authorization gate as `bbt-audit`:
  the target **must** match `--scope` (e.g. `~/scope.txt`) and the operator must
  pass `--authorized` (or type `AUTHORIZED`) before a single packet is sent.
- URL-driven: `--target https://host:port/login` derives scheme, host, port and
  form path automatically; `--user-field` / `--pass-field` / `--fail-string` /
  `--form-params` / `--form-path` override the defaults (`user`, `pass`,
  `invalid`).
- Routing: `--tor` (proxychains4 + `/etc/proxychains4.conf`), `--proxy
  HOST:PORT` (writes a temporary proxychains conf, supports `socks4://` and
  `socks5://`), or direct. `--tor` and `--proxy` are mutually exclusive.
- Conservative by design: `-t 1 -W 3` defaults, one username via `--login` or
  `--logins FILE`, wordlist defaults to `~/Desktop/crunch_list.txt`.
- Every run writes a timestamped directory under
  `~/.local/state/bbt-credtest/` containing hydra's raw `-o` output and a
  `report.md` recording target, scope, module, form spec, routing, rate and
  whether a valid pair was found.
- `--check-scope URL --scope FILE` exits non-zero when out of scope, so it can
  gate other tooling from scripts or CI.
- Registered in `modules/workflows.sh` and the launcher's Audit category
  (login form test, test via Tor, scope check).

### Added — bbt-audit: caching headers, machine-readable summary and remediation diffing
- `scripts/bbt-audit.sh` now checks **caching headers** (Cache-Control, Pragma,
  Expires) with cookie-interaction logic: caching of pages that set cookies is
  flagged, while absent caching headers on a cookie-free response are reported
  as informational only.
- Every run writes a machine-readable **summary** next to the report:
  `summary.tsv` (always) and `summary.json` (when `--json` is passed or
  `python3`/`jq` is available), so results feed CI, dashboards and the diff.
- New **`--diff PREV`** option compares a run against a previous one and reports
  findings as *fixed / regressed / changed / new / removed*, written into the
  report's "Changes vs previous audit" section for remediation tracking.
- Fixes: the home-page fetch was writing headers to the wrong file, which
  broke all header detection; sensitive-path and discovery probes now use the
  target's own scheme/port (`$BASE`) instead of hard-coded `https://$AUTHORITY`;
  scope entries of the form `host` or `host:port` (no path) normalise to `/`;
  the cookie-flags loop was rewritten so `record` calls no longer run in a
  lost subshell.
- Tested against live targets on the Kali VM: a fully-secured server (all
  security + caching headers present → `ok`) and a bare `python3 http.server`
  (no headers → warnings), plus a `--diff` between the two runs showing the
  header regressions.

## 2.8.2

### Added — passive web security audit tool
- `scripts/bbt-audit.sh`: safe, scope-gated passive web security audit for
  authorized targets. Checks TLS certificate, HTTP→HTTPS redirect, security
  headers (HSTS, CSP, X-Frame-Options, nosniff, Referrer-Policy,
  Permissions-Policy), cookie flags (Secure/HttpOnly/SameSite), information
  disclosure (Server, X-Powered-By), sensitive paths (.git/, .env, admin/,
  etc.) and discovery files (robots.txt, sitemap.xml). Outputs a Markdown
  report with coloured summary table to `~/bbt/audit-<host>-<time>/`.
- Integrated into `modules/workflows.sh` (installation), `provision.sh`
  (verification loop), and `menu/bbt-os-launcher.py` (new "Audit" category
  with health-check and three menu items).
- README documents usage, options and the checks performed.
- No exploitation, no injection, no brute-force — safe for production.

## 2.8.1

### Added — bug disclosure & report resources
- New README section listing the disclosure/report sources used to track fresh
  web bugs: HackerOne disclosed reports, HackerOne Hacktivity, Bugcrowd
  disclosures, NVD, BugBountyHunter disclosed reports and HuntDeck.
- Reminder that public disclosures are for learning and authorized testing only;
  a public report does not grant permission to test the same target.

## 2.8.0

### Added — Android (Termux) install
- `scripts/bbt-os-termux.sh` + `install-termux.sh`: install BBT OS on an Android
  phone/tablet inside Termux. Sets up a Kali userland under `proot-distro`
  (no root, no custom recovery) and applies the overlay headlessly.
- Installs `bbt` and `bbt-shell` launchers on the Termux side; re-running the
  script updates the install (apt layers are idempotent).
- Works fully offline-first: the Kali rootfs is cached under
  `$PREFIX/var/lib/proot-distro/installed-rootfs/kali` and reused on re-run.

### Added — headless / container mode
- `provision.sh --headless`: no desktop, systemd, kernel, boot, lock, smartcard,
  wifi, MobSF or Windows/AD layers — keeps web + Android-analysis + toolkit +
  workflows + audit. Pins the target to root for proot/chroot installs.
- The systemd services block is now guarded, so provisioning no longer errors in
  containers/proot where systemd is absent.

### Changed
- Project page (`docs/index.html`, `gh-pages`) refreshed for v2.8.0.
- Bumped `VERSION` from 2.7.0 to 2.8.0.

## 2.7.0

### Added — automated hunting
- `scripts/bbt-autohunt.sh`: one-command, scope-gated pipeline (subdomain discovery → live host probe → fingerprint/TLS → nuclei/dalfox/nikto/ffuf/commix → report).
- `scripts/bbt-report.py`: converts run output into a Markdown report with findings, PoC guidance and remediation notes.
- Installed in the VM as `bbt-autohunt`.

### Added — expanded bug-bounty toolset
- `packages/web.txt`: added `dirsearch`, `commix`, `dalfox`, `dnsrecon`, `fierce`, `recon-ng`, `sslscan`, `testssl.sh`, `burpsuite`, `metasploit-framework`, `wireshark` and `john`.
- `provision.sh` verification now checks for all of the above binaries, so a clean install confirms they are present instead of silently omitting them.
- `scripts/bbt-os-doctor.sh`: added health checks for the new tools (`msfconsole`, `burpsuite`, `wireshark`, `dalfox`, `dirsearch`, `commix`, `dnsrecon`, `fierce`, `recon-ng`, `sslscan`, `testssl.sh`, `john`).
- `README.md`: new "Exploitation / proxy" row and updated Web/Recon tool list.

### Fixed (from 2.6.2, retained)
- `scripts/bbt-os-doctor.sh`: `probe()` now captures the real `timeout` exit code instead of the last pipeline stage.
- `scripts/bbt-os-doctor.sh --fix`: no longer skips every `kali-tools-web` package, so required web tools can actually be repaired.
- `scripts/bbt-wifi.sh`: value-taking options report a usage error instead of aborting under `set -u`.
- `uninstall.sh`: removes only the BBT lock-dialog CSS block, preserving user rules appended after it.
- `menu/bbt-os-launcher.py`: text-only modes work without GTK; no leaked temp runner; `git pull` now reinstalls the toolkit.

### Changed
- Project page (`docs/index.html`, `gh-pages`) refreshed for v2.7.0.
- Bumped `VERSION` from 2.6.1 to 2.7.0.
