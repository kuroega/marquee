#!/usr/bin/env python3
"""Measuring reverse proxy for the player benchmark.

usage: proxy.py [port] [bench dir]

Listens on 127.0.0.1:5300 and forwards to the local AList (127.0.0.1:5299).
Counts response-body bytes and requests (with their Range headers) so both
players are measured at the same point. Optional shaping: a shared token
bucket (Mbit/s) and a fixed delay before each response (latency).

Control endpoints (never forwarded):
  GET  /__bench/stats            -> {"bytes", "requests", "ranges": [...]}
  GET  /__bench/reset            -> zero the counters
  GET  /__bench/config?rate_mbps=40&latency_ms=30   (0 = unlimited / none)
  GET  /__bench/plan             -> plan.json in the bench dir
  POST /__bench/result           -> append the JSON body to results.jsonl
  POST /__bench/log              -> append the body to harness.log
"""
import asyncio
import json
import os
import sys
import time
import urllib.parse

UPSTREAM = ("127.0.0.1", 5299)
HERE = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else os.getcwd()
STATE = {"bytes": 0, "requests": 0, "ranges": []}
CONFIG = {"rate_mbps": 0.0, "latency_ms": 0.0}


class Bucket:
    def __init__(self):
        self.tokens = 0.0
        self.last = time.monotonic()

    async def take(self, n):
        rate = CONFIG["rate_mbps"] * 1_000_000 / 8
        if rate <= 0:
            return
        while True:
            now = time.monotonic()
            self.tokens = min(rate * 0.25, self.tokens + (now - self.last) * rate)
            self.last = now
            if self.tokens >= n:
                self.tokens -= n
                return
            await asyncio.sleep((n - self.tokens) / rate)


BUCKET = Bucket()


async def read_head(reader):
    data = await reader.readuntil(b"\r\n\r\n")
    lines = data.decode("latin-1").split("\r\n")
    return lines[0], [l for l in lines[1:] if l]


def header(headers, name):
    for h in headers:
        k, _, v = h.partition(":")
        if k.strip().lower() == name:
            return v.strip()
    return None


async def respond(writer, status, body, ctype="application/json"):
    if isinstance(body, (dict, list)):
        body = json.dumps(body).encode()
    elif isinstance(body, str):
        body = body.encode()
    writer.write(f"HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {len(body)}\r\nConnection: keep-alive\r\n\r\n".encode() + body)
    await writer.drain()


async def control(method, target, headers, reader, writer):
    url = urllib.parse.urlsplit(target)
    query = dict(urllib.parse.parse_qsl(url.query))
    length = int(header(headers, "content-length") or 0)
    body = await reader.readexactly(length) if length else b""
    name = url.path[len("/__bench/"):]
    if name == "stats":
        await respond(writer, "200 OK", STATE)
    elif name == "reset":
        STATE.update(bytes=0, requests=0, ranges=[])
        await respond(writer, "200 OK", STATE)
    elif name == "config":
        for key in CONFIG:
            if key in query:
                CONFIG[key] = float(query[key])
        await respond(writer, "200 OK", CONFIG)
    elif name == "plan":
        with open(os.path.join(HERE, "plan.json"), "rb") as f:
            await respond(writer, "200 OK", f.read())
    elif name == "result":
        with open(os.path.join(HERE, "results.jsonl"), "ab") as f:
            f.write(body.strip() + b"\n")
        await respond(writer, "200 OK", {"ok": True})
    elif name == "log":
        with open(os.path.join(HERE, "harness.log"), "ab") as f:
            f.write(body.rstrip() + b"\n")
        await respond(writer, "200 OK", {"ok": True})
    else:
        await respond(writer, "404 Not Found", {"error": name})


async def forward(request_line, headers, writer):
    method, target, _ = request_line.split(" ", 2)
    STATE["requests"] += 1
    STATE["ranges"].append(header(headers, "range") or "-")
    up_reader, up_writer = await asyncio.open_connection(*UPSTREAM)
    keep = [h for h in headers if h.split(":", 1)[0].strip().lower() not in ("connection", "keep-alive", "host")]
    up_writer.write((f"{method} {target} HTTP/1.0\r\nHost: {UPSTREAM[0]}:{UPSTREAM[1]}\r\nConnection: close\r\n" + "".join(h + "\r\n" for h in keep) + "\r\n").encode())
    await up_writer.drain()
    status, resp_headers = await read_head(up_reader)
    if CONFIG["latency_ms"] > 0:
        await asyncio.sleep(CONFIG["latency_ms"] / 1000)
    length = header(resp_headers, "content-length")
    out = [h for h in resp_headers if h.split(":", 1)[0].strip().lower() not in ("connection", "keep-alive", "transfer-encoding")]
    out.append("Connection: keep-alive" if length is not None else "Connection: close")
    writer.write((status.replace("HTTP/1.0", "HTTP/1.1") + "\r\n" + "".join(h + "\r\n" for h in out) + "\r\n").encode())
    remaining = int(length) if length is not None else None
    try:
        if method != "HEAD":
            while remaining is None or remaining > 0:
                chunk = await up_reader.read(min(65536, remaining or 65536))
                if not chunk:
                    break
                await BUCKET.take(len(chunk))
                writer.write(chunk)
                await writer.drain()
                STATE["bytes"] += len(chunk)
                if remaining is not None:
                    remaining -= len(chunk)
    finally:
        up_writer.close()
    return length is not None


async def handle(reader, writer):
    try:
        while True:
            try:
                request_line, headers = await read_head(reader)
            except (asyncio.IncompleteReadError, ConnectionError):
                return
            method, target, _ = request_line.split(" ", 2)
            if target.startswith("/__bench/"):
                await control(method, target, headers, reader, writer)
                continue
            if not await forward(request_line, headers, writer):
                return
    except (ConnectionError, asyncio.IncompleteReadError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 5300
    server = await asyncio.start_server(handle, "127.0.0.1", port)
    print(f"proxy listening on 127.0.0.1:{port}", flush=True)
    async with server:
        await server.serve_forever()


asyncio.run(main())
