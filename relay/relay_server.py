#!/usr/bin/env python3
"""Zero-dependency Python 3.12 asyncio WebSocket + HTTP relay for VibeHub."""
import asyncio
import base64
import hashlib
import hmac
import json
import os
import signal
import socket
import struct
import time
import urllib.parse
import uuid
import zlib
from typing import Dict, Optional, Set

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
HOST = os.environ.get("RELAY_HOST", "127.0.0.1")
PORT = int(os.environ.get("RELAY_PORT", "17881"))
ACCESS_TOKEN = os.environ.get("ACCESS_TOKEN", "")
BRIDGE_TOKEN = os.environ.get("BRIDGE_TOKEN", ACCESS_TOKEN)
META_PATH = os.environ.get("META_PATH", "/opt/vibe-hub-relay/meta.json")


def safe_equal(a: str, b: str) -> bool:
    if not a or not b:
        return False
    return hmac.compare_digest(a.encode("utf-8"), b.encode("utf-8"))


class WebSocketConn:
    def __init__(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        deflate: bool = False,
        compress_threshold: int = 1024,
        drain_timeout: float = 10.0,
    ):
        self.reader = reader
        self.writer = writer
        self.closed = False
        self.deflate = deflate
        self.compress_threshold = compress_threshold
        self.drain_timeout = drain_timeout
        self._write_lock = asyncio.Lock()

    async def send_frame(self, opcode: int, payload: bytes) -> None:
        if self.closed:
            return
        rsv1 = 0
        if self.deflate and opcode == 0x1 and len(payload) >= self.compress_threshold:
            try:
                co = zlib.compressobj(1, zlib.DEFLATED, -15)
                compressed = co.compress(payload) + co.flush(zlib.Z_SYNC_FLUSH)
                if compressed.endswith(b"\x00\x00\xff\xff"):
                    compressed = compressed[:-4]
                if len(compressed) < len(payload):
                    payload = compressed
                    rsv1 = 0x40
            except Exception:
                pass
        header = bytearray()
        header.append(0x80 | rsv1 | opcode)
        length = len(payload)
        if length < 126:
            header.append(length)
        elif length < 65536:
            header.append(126)
            header.extend(struct.pack("!H", length))
        else:
            header.append(127)
            header.extend(struct.pack("!Q", length))
        async with self._write_lock:
            if self.closed:
                return
            try:
                self.writer.write(bytes(header) + payload)
                await asyncio.wait_for(self.writer.drain(), timeout=self.drain_timeout)
            except Exception:
                self.closed = True
                try:
                    self.writer.close()
                except Exception:
                    pass

    async def send_json(self, obj: dict) -> None:
        data = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        await self.send_frame(0x1, data)

    async def send_pong(self, payload: bytes = b"") -> None:
        await self.send_frame(0xA, payload[:125])

    async def force_close(self) -> None:
        self.closed = True
        try:
            self.writer.close()
            await asyncio.wait_for(self.writer.wait_closed(), timeout=2.0)
        except Exception:
            pass

    async def close(self, code: int = 1000) -> None:
        if self.closed:
            try:
                self.writer.close()
                await asyncio.wait_for(self.writer.wait_closed(), timeout=1.0)
            except Exception:
                pass
            return
        try:
            await self.send_frame(0x8, struct.pack("!H", code))
        except Exception:
            pass
        await self.force_close()

    async def recv_text(self) -> Optional[str]:
        fragments = bytearray()
        frag_opcode = None
        frag_compressed = False
        while not self.closed:
            try:
                hdr = await self.reader.readexactly(2)
            except (asyncio.IncompleteReadError, ConnectionError, OSError):
                self.closed = True
                return None

            b1, b2 = hdr[0], hdr[1]
            fin = (b1 & 0x80) != 0
            rsv1 = (b1 & 0x40) != 0
            opcode = b1 & 0x0F
            masked = (b2 & 0x80) != 0
            length = b2 & 0x7F

            try:
                if length == 126:
                    length = struct.unpack("!H", await self.reader.readexactly(2))[0]
                elif length == 127:
                    length = struct.unpack("!Q", await self.reader.readexactly(8))[0]
                if length > 32 * 1024 * 1024:
                    await self.close(1009)
                    return None
                mask_key = await self.reader.readexactly(4) if masked else None
                payload = await self.reader.readexactly(length) if length else b""
            except (asyncio.IncompleteReadError, ConnectionError, OSError):
                self.closed = True
                return None

            if mask_key and payload:
                # Fast XOR unmasking using int chunks
                ba = bytearray(payload)
                m0, m1, m2, m3 = mask_key
                for i in range(0, len(ba) - 3, 4):
                    ba[i] ^= m0
                    ba[i + 1] ^= m1
                    ba[i + 2] ^= m2
                    ba[i + 3] ^= m3
                rem = len(ba) & 3
                if rem:
                    base = len(ba) - rem
                    for j in range(rem):
                        ba[base + j] ^= mask_key[j]
                payload = bytes(ba)

            if opcode == 0x8:  # Close
                await self.close(1000)
                return None
            if opcode == 0x9:  # Ping
                await self.send_pong(payload)
                continue
            if opcode == 0xA:  # Pong
                continue

            if opcode in (0x1, 0x2):
                if fin:
                    if rsv1 and self.deflate:
                        try:
                            dc = zlib.decompressobj(-15)
                            payload = dc.decompress(payload + b"\x00\x00\xff\xff", 32 * 1024 * 1024)
                        except Exception:
                            await self.close(1007)
                            return None
                    return payload.decode("utf-8", errors="replace")
                frag_opcode = opcode
                frag_compressed = rsv1 and self.deflate
                fragments = bytearray(payload)
            elif opcode == 0x0 and frag_opcode is not None:
                fragments.extend(payload)
                if fin:
                    data = bytes(fragments)
                    if frag_compressed:
                        try:
                            dc = zlib.decompressobj(-15)
                            data = dc.decompress(data + b"\x00\x00\xff\xff", 32 * 1024 * 1024)
                        except Exception:
                            await self.close(1007)
                            return None
                    text = data.decode("utf-8", errors="replace")
                    fragments.clear()
                    frag_opcode = None
                    frag_compressed = False
                    return text
        return None


def compact_thread_for_relay(t: dict, host_id: str) -> dict:
    # Home list never renders full 350-char previews; stripping them slashes
    # initial relay snapshots from ~150 KB gzip down to ~60 KB gzip.
    out = {k: v for k, v in t.items() if k != "preview"}
    out["hostId"] = host_id
    return out


class HostState:
    def __init__(self, host_id: str, name: str):
        self.id = host_id
        self.name = name
        self.ws: Optional[WebSocketConn] = None
        self.online = False
        self.projects: list = []
        self.threads: Dict[str, dict] = {}

    def to_snapshot(self) -> dict:
        return {
            "id": self.id,
            "name": self.name,
            "online": self.online,
            "projects": self.projects,
            "threads": [compact_thread_for_relay(t, self.id) for t in self.threads.values()],
        }


class RelayState:
    def __init__(self):
        self.hosts: Dict[str, HostState] = {}
        self.clients: Set[WebSocketConn] = set()
        # (host_id, thread_id) -> Set[client_ws]
        self.subscriptions: Dict[tuple, Set[WebSocketConn]] = {}
        # relay_req_id -> (client_ws, orig_req_id, host_id, method, thread_id)
        self.pending: Dict[str, tuple] = {}
        self.meta: dict = self._load_meta()

    def _load_meta(self) -> dict:
        default_meta = {
            "threads": {},
            "projects": {},
            "hosts": {},
        }
        try:
            with open(META_PATH, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict):
                for k in ("threads", "projects", "hosts"):
                    if not isinstance(data.get(k), dict):
                        data[k] = default_meta[k]
                return data
        except Exception:
            pass
        return default_meta

    def _save_meta(self) -> None:
        try:
            os.makedirs(os.path.dirname(META_PATH), exist_ok=True)
            tmp = META_PATH + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.meta, f, ensure_ascii=False, indent=2)
            os.replace(tmp, META_PATH)
        except Exception as e:
            print(f"[meta] save error: {e}", flush=True)

    def patch_meta(self, scope: str, key: str, patch: dict) -> Optional[dict]:
        if scope not in ("threads", "projects", "hosts") or not key:
            return None
        bucket = self.meta.setdefault(scope, {})
        current = bucket.get(key, {})
        if not isinstance(current, dict):
            current = {}
        if patch is None:
            bucket.pop(key, None)
            self._save_meta()
            return None
        merged = {**current, **patch}
        # Clean empty keys
        merged = {k: v for k, v in merged.items() if v is not None}
        bucket[key] = merged
        self._save_meta()
        return merged

    def build_snapshot(self) -> dict:
        return {
            "type": "snapshot",
            "hosts": [h.to_snapshot() for h in self.hosts.values()],
        }

    async def broadcast_clients(self, packet: dict) -> None:
        live = [c for c in list(self.clients) if not c.closed]
        dead = [c for c in list(self.clients) if c.closed]
        for c in dead:
            self.clients.discard(c)
        if not live:
            return
        await asyncio.gather(*(c.send_json(packet) for c in live), return_exceptions=True)
        for c in live:
            if c.closed:
                self.clients.discard(c)

    async def cleanup_client(self, ws: WebSocketConn) -> None:
        self.clients.discard(ws)
        to_unsub = []
        for key, subs in list(self.subscriptions.items()):
            if ws in subs:
                subs.discard(ws)
                if not subs:
                    del self.subscriptions[key]
                    to_unsub.append(key)
        for host_id, thread_id in to_unsub:
            host = self.hosts.get(host_id)
            if host and host.online and host.ws:
                await host.ws.send_json(
                    {
                        "type": "request",
                        "id": "unsub-" + uuid.uuid4().hex[:8],
                        "method": "thread.unsubscribe",
                        "params": {"threadId": thread_id},
                    }
                )
        for rid, entry in list(self.pending.items()):
            if entry[0] is ws:
                del self.pending[rid]


relay = RelayState()


async def handle_bridge(ws: WebSocketConn) -> None:
    host_id = None
    try:
        while True:
            raw = await ws.recv_text()
            if raw is None:
                break
            try:
                msg = json.loads(raw)
            except Exception:
                continue
            mtype = msg.get("type")

            if mtype == "ping":
                await ws.send_json({"type": "pong", "ts": msg.get("ts")})
                continue

            if mtype == "hello":
                host_id = str(msg.get("id") or "default")
                host_name = str(msg.get("name") or host_id)
                host = relay.hosts.get(host_id)
                if not host:
                    host = HostState(host_id, host_name)
                    relay.hosts[host_id] = host
                else:
                    if host.ws and host.ws is not ws:
                        await host.ws.close(1000)
                    host.name = host_name
                host.ws = ws
                host.online = True
                print(f"[bridge] online: {host_id} ({host_name})", flush=True)
                await relay.broadcast_clients(
                    {"type": "host.status", "hostId": host_id, "hostName": host_name, "online": True}
                )
                continue

            if not host_id:
                continue
            host = relay.hosts[host_id]

            if mtype == "catalog":
                host.projects = msg.get("projects") or []
                host.threads = {t["id"]: compact_thread_for_relay(t, host_id) for t in (msg.get("threads") or [])}
                print(
                    f"[bridge] catalog {host_id}: projects={len(host.projects)}, threads={len(host.threads)}",
                    flush=True,
                )
                await relay.broadcast_clients(
                    {
                        "type": "catalog.patch",
                        "hostId": host_id,
                        "hostName": host.name,
                        "online": True,
                        "projects": host.projects,
                        "upsert": list(host.threads.values()),
                        "remove": [],
                    }
                )
            elif mtype == "catalog.patch":
                if "projects" in msg and msg["projects"] is not None:
                    host.projects = msg["projects"]
                upsert = [compact_thread_for_relay(t, host_id) for t in (msg.get("upsert") or [])]
                remove = msg.get("remove") or []
                for t in upsert:
                    host.threads[t["id"]] = t
                for tid in remove:
                    host.threads.pop(tid, None)
                patch = {
                    "type": "catalog.patch",
                    "hostId": host_id,
                    "hostName": host.name,
                    "online": True,
                    "upsert": upsert,
                    "remove": remove,
                }
                if "projects" in msg and msg["projects"] is not None:
                    patch["projects"] = host.projects
                await relay.broadcast_clients(patch)
            elif mtype == "response":
                rid = msg.get("id")
                entry = relay.pending.pop(rid, None)
                if entry:
                    client_ws, orig_id, req_host_id, method, thread_id = entry
                    if not client_ws.closed:
                        resp = {"type": "response", "id": orig_id}
                        if "error" in msg and msg["error"] is not None:
                            resp["error"] = msg["error"]
                        else:
                            resp["result"] = msg.get("result")
                            if method == "thread.subscribe" and thread_id:
                                relay.subscriptions.setdefault((req_host_id, thread_id), set()).add(client_ws)
                        await client_ws.send_json(resp)
            elif mtype == "event":
                thread_id = msg.get("threadId")
                event = msg.get("event")
                subs = relay.subscriptions.get((host_id, thread_id), set())
                for c in list(subs):
                    if not c.closed:
                        await c.send_json(
                            {"type": "event", "hostId": host_id, "threadId": thread_id, "event": event}
                        )
    finally:
        if host_id and host_id in relay.hosts:
            host = relay.hosts[host_id]
            if host.ws is ws:
                host.ws = None
                host.online = False
                print(f"[bridge] offline: {host_id}", flush=True)
                await relay.broadcast_clients(
                    {"type": "host.status", "hostId": host_id, "hostName": host.name, "online": False}
                )
                for rid, entry in list(relay.pending.items()):
                    if entry[2] == host_id:
                        relay.pending.pop(rid, None)
                        if not entry[0].closed:
                            await entry[0].send_json(
                                {"type": "response", "id": entry[1], "error": "主机已离线"}
                            )
        await ws.close()


async def handle_client(ws: WebSocketConn) -> None:
    relay.clients.add(ws)
    print(f"[client] connected (total={len(relay.clients)})", flush=True)
    try:
        await ws.send_json({"type": "welcome", "mode": "relay", "serverTime": int(time.time() * 1000)})
        await ws.send_json(relay.build_snapshot())
        await ws.send_json({"type": "meta.snapshot", "meta": relay.meta})
        while True:
            raw = await ws.recv_text()
            if raw is None:
                break
            try:
                msg = json.loads(raw)
            except Exception:
                continue
            mtype = msg.get("type")
            if mtype == "ping":
                await ws.send_json({"type": "pong", "ts": msg.get("ts"), "serverTime": int(time.time() * 1000)})
                continue
            if mtype == "meta.patch":
                scope = str(msg.get("scope") or "")
                key = str(msg.get("key") or "")
                patch = msg.get("patch")
                updated = relay.patch_meta(scope, key, patch if isinstance(patch, dict) else None)
                await relay.broadcast_clients(
                    {"type": "meta.patch", "scope": scope, "key": key, "value": updated}
                )
                continue
            if mtype == "meta.replace":
                incoming = msg.get("meta")
                if isinstance(incoming, dict):
                    for k in ("threads", "projects", "hosts"):
                        if isinstance(incoming.get(k), dict):
                            relay.meta[k] = incoming[k]
                    relay._save_meta()
                    await relay.broadcast_clients({"type": "meta.snapshot", "meta": relay.meta})
                continue
            if mtype == "meta.get":
                await ws.send_json({"type": "meta.snapshot", "meta": relay.meta})
                continue
            if mtype == "request" and isinstance(msg.get("id"), str):
                orig_id = msg["id"]
                method = msg.get("method", "")
                params = msg.get("params") or {}
                host_id = msg.get("hostId") or next((h.id for h in relay.hosts.values() if h.online), None)
                host = relay.hosts.get(host_id) if host_id else None
                if not host or not host.online or not host.ws:
                    await ws.send_json({"type": "response", "id": orig_id, "error": "目标主机离线"})
                    continue

                thread_id = params.get("threadId")
                if method == "thread.unsubscribe" and thread_id:
                    key = (host_id, thread_id)
                    subs = relay.subscriptions.get(key)
                    if subs:
                        subs.discard(ws)
                        if not subs:
                            del relay.subscriptions[key]
                            await host.ws.send_json(
                                {
                                    "type": "request",
                                    "id": "unsub-" + uuid.uuid4().hex[:8],
                                    "method": "thread.unsubscribe",
                                    "params": {"threadId": thread_id},
                                }
                            )
                    await ws.send_json({"type": "response", "id": orig_id, "result": {}})
                    continue

                rid = uuid.uuid4().hex
                relay.pending[rid] = (ws, orig_id, host_id, method, thread_id)
                await host.ws.send_json({"type": "request", "id": rid, "method": method, "params": params})
    finally:
        await relay.cleanup_client(ws)
        print(f"[client] disconnected (total={len(relay.clients)})", flush=True)
        await ws.close()


async def send_http(writer: asyncio.StreamWriter, status: str, body: bytes, content_type: str = "text/plain") -> None:
    resp = (
        f"HTTP/1.1 {status}\r\n"
        f"Content-Type: {content_type}\r\n"
        f"Content-Length: {len(body)}\r\n"
        f"Connection: close\r\n\r\n"
    ).encode("utf-8") + body
    writer.write(resp)
    await writer.drain()
    writer.close()
    try:
        await writer.wait_closed()
    except Exception:
        pass


async def handle_connection(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    try:
        raw_head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=10)
    except Exception:
        writer.close()
        return

    lines = raw_head.decode("utf-8", errors="replace").split("\r\n")
    if not lines:
        writer.close()
        return
    parts = lines[0].split(" ")
    if len(parts) < 2:
        writer.close()
        return
    path_raw = parts[1]
    parsed = urllib.parse.urlparse(path_raw)
    path = parsed.path
    query = urllib.parse.parse_qs(parsed.query)

    headers = {}
    for line in lines[1:]:
        if ":" in line:
            k, v = line.split(":", 1)
            headers[k.strip().lower()] = v.strip()

    if path.endswith("/health") or path == "/health":
        body = json.dumps(
            {
                "ok": True,
                "mode": "relay",
                "hosts": [
                    {
                        "id": h.id,
                        "name": h.name,
                        "online": h.online,
                        "projects": len(h.projects),
                        "threads": len(h.threads),
                    }
                    for h in relay.hosts.values()
                ],
                "clients": len(relay.clients),
            },
            ensure_ascii=False,
        ).encode("utf-8")
        await send_http(writer, "200 OK", body, "application/json")
        return

    if headers.get("upgrade", "").lower() != "websocket" or "sec-websocket-key" not in headers:
        await send_http(writer, "404 Not Found", b"Not Found")
        return

    auth = headers.get("authorization", "")
    token = auth[7:].strip() if auth.startswith("Bearer ") else (query.get("token", [""])[0])

    is_bridge = path.endswith("/ws/bridge")
    is_client = path.endswith("/ws/client") or path.endswith("/ws")

    if is_bridge:
        if not safe_equal(token, BRIDGE_TOKEN):
            await send_http(writer, "401 Unauthorized", b"Unauthorized")
            return
    elif is_client:
        if not safe_equal(token, ACCESS_TOKEN):
            await send_http(writer, "401 Unauthorized", b"Unauthorized")
            return
    else:
        await send_http(writer, "404 Not Found", b"Not Found")
        return

    sock = writer.get_extra_info("socket")
    if sock is not None:
        try:
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except Exception:
            pass

    req_ext = headers.get("sec-websocket-extensions", "")
    deflate = "permessage-deflate" in req_ext.lower()
    ext_header = (
        "Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover\r\n"
        if deflate
        else ""
    )

    accept_key = base64.b64encode(
        hashlib.sha1((headers["sec-websocket-key"] + WS_GUID).encode("utf-8")).digest()
    ).decode("ascii")
    handshake = (
        "HTTP/1.1 101 Switching Protocols\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        f"{ext_header}"
        f"Sec-WebSocket-Accept: {accept_key}\r\n\r\n"
    ).encode("utf-8")
    writer.write(handshake)
    await writer.drain()

    ws = WebSocketConn(reader, writer, deflate=deflate)
    if is_bridge:
        await handle_bridge(ws)
    else:
        await handle_client(ws)


async def main() -> None:
    if not ACCESS_TOKEN:
        raise SystemExit("ACCESS_TOKEN must be set")
    server = await asyncio.start_server(handle_connection, HOST, PORT, limit=16 * 1024 * 1024)
    print(f"[relay] listening on http://{HOST}:{PORT}", flush=True)
    stop_event = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            pass
    async with server:
        await stop_event.wait()


if __name__ == "__main__":
    asyncio.run(main())
