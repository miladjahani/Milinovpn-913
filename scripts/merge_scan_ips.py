#!/usr/bin/env python3
"""Merge assets/mili/scan_ips.txt into assets/mili/ip_pool.json.

The scanner source file uses "#CC" sections followed by "ip:port" lines
("IPv6" uses the "[addr]:port" form).  Existing pool entries are kept as-is;
new entries are appended with their own port.  Run it after you edit the
source file:

    python3 scripts/merge_scan_ips.py
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
POOL = ROOT / "assets" / "mili" / "ip_pool.json"
SOURCE = ROOT / "assets" / "mili" / "scan_ips.txt"

NAMES = {
    "AE": "United Arab Emirates",
    "AU": "Australia",
    "BR": "Brazil",
    "CA": "Canada",
    "CH": "Switzerland",
    "CUSTOM": "Cloudflare IPv6",
    "DE": "Germany",
    "ES": "Spain",
    "FI": "Finland",
    "FR": "France",
    "GB": "United Kingdom",
    "IE": "Ireland",
    "IN": "India",
    "JP": "Japan",
    "LV": "Latvia",
    "NL": "Netherlands",
    "PL": "Poland",
    "SE": "Sweden",
    "SG": "Singapore",
    "TR": "Turkey",
    "US": "United States",
}

LINE = re.compile(r"^(?P<ip>\[[0-9a-fA-F:]+\]|[0-9.]+):(?P<port>\d{1,5})$")


def load_source():
    country = ""
    out = []
    for raw in SOURCE.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#"):
            code = line.lstrip("#").strip().upper()
            if code:
                country = code
            continue
        m = LINE.match(line)
        if not m:
            print(f"skip unparsed line: {line}", file=sys.stderr)
            continue
        ip = m.group("ip")
        if ip.startswith("["):
            ip = ip[1:-1]
        out.append({"ip": ip, "country": country or "ZZ", "port": int(m.group("port"))})
    return out


def main():
    data = json.loads(POOL.read_text(encoding="utf-8"))
    entries = []
    seen = set()
    for e in data["ips"]:
        ip = e["ip"]
        if ip in seen:
            continue
        seen.add(ip)
        item = {"ip": ip, "country": e.get("country", "ZZ")}
        port = int(e.get("port", 443))
        if port != 443:
            item["port"] = port
        entries.append(item)
    kept = len(entries)

    added = 0
    for e in load_source():
        if e["ip"] in seen:
            continue
        seen.add(e["ip"])
        item = {"ip": e["ip"], "country": e["country"]}
        if e["port"] != 443:
            item["port"] = e["port"]
        entries.append(item)
        added += 1

    counts = {}
    for e in entries:
        counts[e["country"]] = counts.get(e["country"], 0) + 1
    countries = [
        {"code": code, "name": NAMES.get(code, code), "count": n}
        for code, n in sorted(counts.items())
    ]

    data["ips"] = entries
    data["countries"] = countries
    data["total"] = len(entries)
    data["source"] = "MiliConfig scanner list + legacy pool (deduped by IP, port kept per IP)"
    POOL.write_text(
        json.dumps(data, ensure_ascii=False, indent=1) + "\n", encoding="utf-8"
    )
    odd = sum(1 for e in entries if e.get("port", 443) != 443)
    print(
        f"pool: {len(entries)} IPs ({kept} kept, {added} added), "
        f"{len(countries)} countries, {odd} on a non-443 port"
    )


if __name__ == "__main__":
    main()
