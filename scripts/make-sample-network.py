#!/usr/bin/env python3
"""Writes the invented network that replay mode and the tests use: 24 infrastructure devices, 73 clients
and a few remembered ones. Nothing here comes from a real network: MACs start 02:00:00 and addresses are
from the documentation ranges. The same script always writes the same files.

Usage: scripts/make-sample-network.py"""
import json
from datetime import datetime, timezone
from pathlib import Path

EPOCH = 1_766_664_000  # matches ReplayTime.epoch
OUT = Path(__file__).resolve().parent.parent / "Sources/NetMonServices/Replay/Sample"
SITE = "00000000-0000-4000-8000-000000000001"


def mac(kind, n):
    return f"02:00:00:{kind:02x}:00:{n:02x}"


def uid(kind, n):
    return f"00000000-0000-4000-8000-{kind:04d}{n:08d}"


# name, type, parent index, parent port, online
HUBS = [
    ("Gateway", "udm", None, None, True),
    ("SW01", "usw", 0, 1, True), ("SW02", "usw", 0, 2, True), ("SW03", "usw", 0, 3, True),
    ("SW04", "usw", 1, 5, True), ("SW05", "usw", 1, 6, True), ("SW06", "usw", 2, 7, True),
    ("SW07", "usw", 3, 5, True), ("SW08", "usw", 6, 2, True),
    ("AP-Attic", "uap", 1, 8, True), ("AP-Hall", "uap", 2, 8, True), ("AP-Office", "uap", 3, 8, True),
    ("AP-Garden", "uap", 7, 4, True), ("AP-Garage", "uap", 5, 4, True),
    ("SW09", "usw", 1, 9, False), ("SW10", "usw", 1, 10, False), ("SW11", "usw", 2, 9, False),
    ("SW12", "usw", 3, 9, False), ("SW13", "usw", 4, 2, False), ("SW14", "usw", 7, 2, False),
    ("SW15", "usw", None, None, False), ("AP-Shed", "uap", 7, 6, False), ("AP-Guest", "uap", 2, 10, False),
    ("AP-Porch", "uap", 5, 6, False),
]
WIRED = ["desktop", "nas", "printer", "tv", "pihole", "camera", "console", "hub", "server", "bridge"]
IOT = {"tv", "camera", "console", "hub", "speaker", "bulb", "sensor", "thermostat"}
WIFI = ["laptop", "phone", "tablet", "speaker", "bulb", "sensor", "watch", "thermostat"]


def hub_ip(n):
    return f"192.0.2.{n + 1}"


def client_ip(n):
    return f"198.51.100.{n + 10}"


def main():
    devices, legacy, answers = [], [], {}
    for n, (name, kind, parent, port, online) in enumerate(HUBS):
        m = mac(1, n)
        features = {"udm": ["switching"], "usw": ["switching"], "uap": ["accessPoint"]}[kind]
        model = {"udm": "UDM Pro", "usw": "USW Flex", "uap": "U6 Lite"}[kind]
        devices.append({"id": uid(1, n), "macAddress": m, "ipAddress": hub_ip(n), "name": name, "model": model,
                        "state": "ONLINE" if online else "OFFLINE", "features": features})
        rate = 40_000 * (1 + n % 5) ** 3
        row = {"mac": m, "ip": hub_ip(n), "name": name, "type": kind, "model": model, "state": int(online), "port_table": [],
               "connection_network_name": "LAN"}
        if parent is not None:
            row["uplink"] = {"type": "wire", "uplink_mac": mac(1, parent), "uplink_remote_port": port, "port_idx": 1}
        elif online:
            row["uplink"] = {"type": "wire", "port_idx": 9}
        if online:
            row["uptime"] = 86_400 * (n + 3) + 1_234
            row["uplink"].update({"rx_bytes-r": rate * 4.5, "tx_bytes-r": rate * 0.5})
            answers[hub_ip(n)] = m
        legacy.append(row)

    switches = [n for n, h in enumerate(HUBS) if h[1] == "usw" and h[4]]
    points = [n for n, h in enumerate(HUBS) if h[1] == "uap" and h[4]]
    clients, stations = [], []
    ports = {n: 10 for n in switches}
    for n in range(73):
        wired = n < 38
        kinds = WIRED if wired else WIFI
        base = kinds[n % len(kinds)]
        name = "macbook" if n == 38 else f"{base}-{n + 1:02d}"
        parent = switches[n % len(switches)] if wired else points[n * n % len(points)]
        # two devices connected within the last five minutes
        connected = {40: 100, 57: 280}.get(n, 3_600 * (n + 1) + 77 * n)
        m = mac(2, n)
        stamp = datetime.fromtimestamp(EPOCH - connected, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        clients.append({"id": uid(2, n), "macAddress": m, "ipAddress": client_ip(n), "name": name, "connectedAt": stamp,
                        "type": "WIRED" if wired else "WIRELESS", "uplinkDeviceId": uid(1, parent), "access": {"type": "DEFAULT"}})
        rate = 3_000.5 * (1 + n % 7) ** 4
        row = {"mac": m, "ip": client_ip(n), "hostname": name + ".local", "is_wired": wired, "uptime": connected, "last_seen": EPOCH,
               "network": "IoT" if base in IOT else "Guest" if base == "tablet" else "LAN"}
        if wired:
            # clients 36 and 37 share one port, as behind an unmanaged switch
            port = ports[parent] if n != 37 else ports[switches[36 % len(switches)]] - 1
            if n == 37:
                parent = switches[36 % len(switches)]
                clients[-1]["uplinkDeviceId"] = uid(1, parent)
            else:
                ports[parent] += 1
            row.update({"sw_mac": mac(1, parent), "sw_port": port})
            if n % 2 == 0 and n != 36:
                row.update({"wired-tx_bytes-r": rate, "wired-rx_bytes-r": rate / 6})
            legacy[parent]["port_table"].append({"port_idx": port, "name": f"Port {port}", "up": True,
                                                 "tx_bytes-r": rate, "rx_bytes-r": rate / 6})
        else:
            row.update({"ap_mac": mac(1, parent), "essid": "sample", "tx_bytes-r": rate, "rx_bytes-r": rate / 8})
        stations.append(row)
        if n % 6 != 5:
            answers[client_ip(n)] = m

    users = [{"mac": c["mac"], "hostname": c["hostname"], "is_wired": c["is_wired"], "last_seen": EPOCH, "last_ip": c["ip"],
              "last_connection_network_name": c["network"]} for c in stations]
    for n, (name, days, parent, wired) in enumerate([
        ("old-laptop", 3, 9, False), ("guest-phone", 12, 10, False), ("spare-tv", 25, 2, True),
        ("lost-tag", 8, None, False), ("ancient-pc", 400, 1, True),
    ]):
        row = {"mac": mac(3, n), "hostname": name, "is_wired": wired, "last_seen": EPOCH - days * 86_400, "last_ip": f"203.0.113.{n + 5}"}
        if name != "lost-tag":
            row["last_connection_network_name"] = "Guest" if name == "guest-phone" else "IoT" if name == "spare-tv" else "LAN"
        if parent is not None:
            row["last_uplink_mac"] = mac(1, parent)
            if wired:
                row["last_uplink_remote_port"] = 20 + n
        users.append(row)

    steps = [
        {"after": 14, "mac": mac(2, 45), "online": False}, {"after": 24, "mac": mac(1, 12), "online": False},
        {"after": 60, "mac": mac(2, 45), "online": True}, {"after": 90, "mac": mac(1, 12), "online": True},
    ]

    def official(rows):
        return {"offset": 0, "limit": 200, "count": len(rows), "totalCount": len(rows), "data": rows}

    def old(rows):
        return {"meta": {"rc": "ok"}, "data": rows}

    files = {
        "official-sites": official([{"id": SITE, "internalReference": "default", "name": "Sample"}]),
        "official-devices": official(devices), "official-clients": official(clients),
        "legacy-devices": old(legacy), "legacy-clients": old(stations), "legacy-users": old(users),
        "steps": steps, "answers-ping": answers,
    }
    OUT.mkdir(parents=True, exist_ok=True)
    for name, body in files.items():
        (OUT / f"{name}.json").write_text(json.dumps(body, indent=1, sort_keys=True) + "\n")
    print(f"{len(devices)} infrastructure devices, {len(clients)} clients, {len(users) - len(clients)} remembered")


main()
