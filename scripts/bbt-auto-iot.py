#!/usr/bin/env python3
"""Safe, non-destructive probes for IoT / smart-home / industrial services.

Used by bbt-auto. Only performs read-only negotiation checks (MQTT CONNECT
without credentials, RTSP OPTIONS, HTTP GET on well-known status endpoints)
and prints one finding per line as tab-separated fields:

    severity \t title \t status \t evidence \t remediation

No credentials are guessed and no state-changing request is sent.
"""
from __future__ import annotations

import argparse
import socket
import ssl
import sys
import urllib.error
import urllib.request

TIMEOUT = 5.0
UA = "bbt-auto/1.0 (authorized assessment)"

HTTP_PORTS = [80, 443, 8000, 8008, 8080, 8081, 8123, 8443, 8888, 5000, 8086, 1880, 7547]
TLS_PORTS = {443, 8443, 9443}


def emit(severity: str, title: str, status: str, evidence: str, remediation: str) -> None:
    clean = lambda s: str(s).replace("\t", " ").replace("\n", " ").replace("\r", " ").strip()
    print("\t".join(clean(x) for x in (severity, title, status, evidence, remediation)))


def http_get(host: str, port: int, path: str):
    scheme = "https" if port in TLS_PORTS else "http"
    url = f"{scheme}://{host}:{port}{path}"
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    ctx = ssl._create_unverified_context()
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT, context=ctx) as resp:
            body = resp.read(4096).decode("utf-8", "replace")
            return url, resp.status, dict(resp.headers), body
    except urllib.error.HTTPError as exc:
        try:
            body = exc.read(2048).decode("utf-8", "replace")
        except Exception:
            body = ""
        return url, exc.code, dict(exc.headers or {}), body
    except Exception as exc:  # noqa: BLE001
        return url, 0, {}, str(exc)


def probe_web(host: str, port: int) -> None:
    urls = {}
    for path in ("/", "/api/", "/api/config", "/api/states", "/onvif/device_service",
                 "/cgi-bin/luci/", "/setup", "/login", "/api/v1/status", "/metrics"):
        url, code, headers, body = http_get(host, port, path)
        urls[path] = (url, code, headers, body)

    url, code, headers, _ = urls["/api/config"]
    if code == 200 and "application/json" in (headers.get("Content-Type", "") + headers.get("content-type", "")):
        emit("high", "Home Assistant API reachable without authentication",
             "CONFIRMED", f"GET {url} -> 200 without Authorization",
             "Enable authentication and restrict the API to trusted networks.")
    url, code, headers, _ = urls["/api/states"]
    if code == 200 and port == 8123:
        emit("high", "Home Assistant states exposed without authentication",
             "CONFIRMED", f"GET {url} -> 200 without Authorization",
             "Set a long-lived token requirement, disable unauthenticated access and firewall port 8123.")
    url, code, _, body = urls["/cgi-bin/luci/"]
    if code in (200, 302) and ("luci" in body.lower() or "openwrt" in body.lower() or code == 302):
        emit("medium", "Router admin interface (LuCI/OpenWrt) exposed",
             "UNCONFIRMED", f"GET {url} -> {code}",
             "Disable WAN management, enforce strong admin credentials and restrict management VLANs.")
    url, code, _, body = urls["/onvif/device_service"]
    if code in (200, 400, 401, 500) and ("onvif" in body.lower() or code == 200):
        emit("medium", "ONVIF camera service exposed",
             "UNCONFIRMED", f"POST/GET {url} -> {code}",
             "Change default camera credentials, disable ONVIF on untrusted networks and isolate IoT VLANs.")
    url, code, _, body = urls["/"]
    if code == 200:
        title = ""
        lower = body.lower()
        if "<title>" in lower:
            start = lower.index("<title>") + 7
            end = lower.find("</title>", start)
            title = body[start:end if end > 0 else start + 80].strip()
        for marker in ("home assistant", "node-red", "tuya", "hive", "smart home", "router",
                       "camera", "hikvision", "dahua", "mqtt", "printer", "nas"):
            if marker in lower or marker in title.lower():
                emit("info", f"IoT/smart-home web interface exposed ({marker})",
                     "UNCONFIRMED", f"GET {url} -> 200, title={title or '-'}",
                     "Restrict the management interface to a trusted network and change default credentials.")
                break
    for path in ("/setup", "/api/v1/status"):
        url, code, _, _ = urls[path]
        if code == 200:
            emit("info", f"IoT management/status endpoint reachable ({path})",
                 "UNCONFIRMED", f"GET {url} -> 200",
                 "Require authentication and limit management endpoints to trusted networks.")


def mqtt_anonymous(host: str, port: int) -> None:
    # MQTT 3.1.1 CONNECT, clean session, client id "bbt-probe", no credentials.
    payload = b"\x10\x12\x00\x04MQTT\x04\x02\x00\x3c\x00\x09bbt-probe"
    try:
        with socket.create_connection((host, port), timeout=TIMEOUT) as sock:
            sock.sendall(payload)
            data = sock.recv(4)
    except OSError as exc:
        emit("info", "MQTT port reachable but CONNECT probe failed", "UNCONFIRMED",
             f"{host}:{port}: {exc}", "Restrict MQTT to the IoT network.")
        return
    if len(data) >= 4 and data[0] == 0x20:
        rc = data[3]
        if rc == 0:
            emit("high", "MQTT broker allows anonymous connections", "CONFIRMED",
                 f"{host}:{port} CONNECT without credentials -> CONNACK rc=0",
                 "Enable MQTT authentication/ACLs, disable anonymous access and use TLS on 8883.")
        elif rc == 5:
            emit("info", "MQTT broker requires authentication", "INFO",
                 f"{host}:{port} CONNECT without credentials -> CONNACK rc=5 (not authorized)",
                 "Keep authentication enabled and isolate the broker.")
        else:
            emit("low", "MQTT broker returned an error for anonymous CONNECT", "INFO",
                 f"{host}:{port} CONNACK rc={rc}", "Review MQTT ACLs.")


def rtsp_options(host: str, port: int) -> None:
    req = (f"OPTIONS rtsp://{host}:{port}/ RTSP/1.0\r\nCSeq: 1\r\n"
           f"User-Agent: {UA}\r\n\r\n").encode()
    try:
        with socket.create_connection((host, port), timeout=TIMEOUT) as sock:
            sock.sendall(req)
            data = sock.recv(1024).decode("utf-8", "replace")
    except OSError as exc:
        emit("info", "RTSP port did not answer OPTIONS", "UNCONFIRMED",
             f"{host}:{port}: {exc}", "Restrict camera/streaming services.")
        return
    first = data.splitlines()[0].strip() if data else ""
    if "200" in first:
        emit("medium", "RTSP camera/media stream reachable without authentication", "CONFIRMED",
             f"{host}:{port} OPTIONS -> {first}",
             "Require RTSP authentication, change default camera passwords and segment cameras.")
    elif "401" in first:
        emit("info", "RTSP service exposes an authenticated stream endpoint", "INFO",
             f"{host}:{port} OPTIONS -> {first}", "Keep authentication enabled and isolate cameras.")
    elif first:
        emit("low", "RTSP service responded", "UNCONFIRMED", f"{host}:{port} -> {first}",
             "Limit access to trusted networks.")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", required=True)
    ap.add_argument("--ports", default="", help="comma separated TCP ports that are open")
    args = ap.parse_args()
    host = args.host
    try:
        ports = {int(p) for p in args.ports.split(",") if p.strip()}
    except ValueError:
        ports = set()

    for port in sorted(ports & set(HTTP_PORTS)):
        probe_web(host, port)
    if ports & {1883, 8883}:
        mqtt_anonymous(host, 1883 if 1883 in ports else 8883)
    for port in sorted(ports & {554, 8554}):
        rtsp_options(host, port)
    if 502 in ports:
        emit("high", "Modbus/TCP service exposed", "UNCONFIRMED",
             f"{host}:502 accepts TCP connections",
             "Never expose Modbus to untrusted networks; require VPN/allowlisting and PLC authentication.")
    if 102 in ports:
        emit("high", "Siemens S7 (ISO-TSAP) service exposed", "UNCONFIRMED",
             f"{host}:102 accepts TCP connections",
             "Isolate OT networks, block port 102 at the perimeter and use PLC protection levels.")
    if 7547 in ports:
        emit("high", "TR-069 CWMP management service exposed", "UNCONFIRMED",
             f"{host}:7547 accepts TCP connections",
             "Disable remote CWMP management on CPE/routers or restrict it to the ISP ACS.")
    if 47808 in ports:
        emit("medium", "BACnet service exposed", "UNCONFIRMED",
             f"{host}:47808/udp reachable", "Segment building-automation networks and block BACnet at the edge.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
