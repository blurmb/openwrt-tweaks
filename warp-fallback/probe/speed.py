#!/usr/bin/env python3
"""One 1 MiB HTTPS transfer per selected live Steer output, run on the router."""
import http.client
import json
import socket
import ssl
import subprocess
import sys
import time

HOST = "speed.cloudflare.com"
SIZE = 1024 * 1024
STATUS = "/var/lib/steer/status.json"


def device_for(ip, mark=None):
    cmd = ["ip", "-4", "route", "get", ip]
    if mark is not None:
        cmd.extend(["mark", str(mark)])
    route = subprocess.check_output(cmd, stderr=subprocess.DEVNULL).decode().split()
    return route[route.index("dev") + 1]


def download(name, outputs, ip, ctx):
    with socket.socket() as sock:
        sock.settimeout(6)
        if name == "direct":
            device = device_for(ip)
            if device in {out.get("device") for out in outputs.values()}:
                raise ValueError("default route through Steer")
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, device.encode() + b"\0")
        else:
            out = outputs[name]
            mark = int(str(out["mark"]), 0)
            if not out["up"] or not mark or device_for(ip, mark) != out["device"]:
                raise ValueError("inactive output or route mismatch")
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, mark)
        start = time.monotonic()
        sock.connect((ip, 443))
        with ctx.wrap_socket(sock, server_hostname=HOST) as tls:
            tls.sendall((f"GET /__down?bytes={SIZE} HTTP/1.1\r\nHost: {HOST}\r\n"
                         "Accept-Encoding: identity\r\nConnection: close\r\n\r\n").encode())
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                if response.status != 200:
                    raise ValueError("HTTP status")
                count = 0
                while count < SIZE:
                    data = response.read(min(SIZE - count, 32768))
                    if not data:
                        raise ValueError("short response")
                    count += len(data)
                    if time.monotonic() - start > 12:
                        raise TimeoutError
            elapsed = time.monotonic() - start
    return {"output": name, "bytes": count, "ms": round(elapsed * 1000),
            "mbit_s": round(count * 8 / elapsed / 1e6, 2)}


def main(names):
    if not names or "--help" in names:
        print("Usage: python3 -B speed.py direct zmwarp zmwarp2 zmwarp3 zm_vpn3 zmv2_vless")
        return 0
    with open(STATUS, encoding="utf-8") as file:
        outputs = json.load(file)["outputs"]
    if any(n != "direct" and n not in outputs for n in names):
        print("Unknown Steer output", file=sys.stderr)
        return 2
    ctx = ssl.create_default_context()
    ip = socket.getaddrinfo(HOST, 443, socket.AF_INET, socket.SOCK_STREAM)[0][4][0]
    failed = False
    for name in dict.fromkeys(names):
        try:
            result = download(name, outputs, ip, ctx)
        except (OSError, ValueError, KeyError, IndexError, subprocess.SubprocessError,
                http.client.HTTPException) as exc:
            result = {"output": name, "error": type(exc).__name__}
            failed = True
        print(json.dumps(result), flush=True)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
