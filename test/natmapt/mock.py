#!/usr/bin/env python3
"""Lab "internet" for natmapt: TCP STUN, a keep-alive HTTP server and mock APIs on one address.

Usage: mock.py IP CERT KEY
  IP:3478/tcp  STUN
  IP:80        natmap's HTTP keep-alive server
  IP:8443      HTTPS APIs (Cloudflare, Telegram notifications, ntfy), by path
  IP:8081      Telegram Bot API for natmap-bot, download client APIs, and the test control under /ctl/
Control: GET /ctl/calls returns and clears the recorded API calls, POST /ctl/update queues a Telegram
update, POST /ctl/fail {"status": 401, "count": 1} fails the next API calls
(not getUpdates), GET /ctl/records dumps DNS.
"""
import json
import socket
import ssl
import struct
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler
from socketserver import ThreadingTCPServer
from urllib.parse import parse_qs, urlsplit

COOKIE = 0x2112A442
lock = threading.Condition()
calls, updates, fail = [], [], {"status": 0, "count": 0}
# One full page of other records before the one under test.
records = [{"id": f"id{i}", "type": "A", "name": f"h{i}.example.com", "content": "192.0.2.1"} for i in range(150)]
records.append({"id": "target", "type": "A", "name": "web.example.com", "content": "192.0.2.1"})


def stun(ip):
    srv = socket.create_server((ip, 3478))

    def serve(c, src):
        with c:
            while True:
                data = c.recv(2048)
                if len(data) < 20:
                    return
                port = src[1] ^ (COOKIE >> 16)
                raw = bytes(a ^ b for a, b in zip(socket.inet_aton(src[0]), struct.pack("!I", COOKIE)))
                body = struct.pack("!HHBBH", 0x0020, 8, 0, 1, port) + raw
                c.sendall(struct.pack("!HHI", 0x0101, len(body), COOKIE) + data[8:20] + body)

    while True:
        c, src = srv.accept()
        threading.Thread(target=serve, args=(c, src), daemon=True).start()


class Server(ThreadingTCPServer):
    # Not HTTPServer: that one looks up its own name, and the netns has no DNS.
    allow_reuse_address = daemon_threads = True


class Base(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def reply(self, obj, status=200, cookie=None):
        out = json.dumps(obj).encode()
        self.send_response(status)
        if cookie:
            self.send_header("Set-Cookie", cookie + "; path=/")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(out)

    def body(self):
        if self.headers.get("Transfer-Encoding") != "chunked":
            return self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        out = b""  # uclient sends every body chunked
        while size := int(self.rfile.readline(), 16):
            out += self.rfile.read(size)
            self.rfile.readline()
        self.rfile.readline()
        return out.decode()


class KeepAlive(Base):
    def do_GET(self):
        self.reply({})

    do_HEAD = do_GET


class Api(Base):
    def do_GET(self):
        self.handle_any()

    do_POST = do_PUT = do_GET

    def handle_any(self):
        url, raw = urlsplit(self.path), self.body()
        if url.path.startswith("/ctl/"):
            return self.control(url.path[5:], raw)
        if url.path.startswith(("/api/v2/", "/transmission/", "/json")):
            return self.client_api(url.path, raw)
        try:
            data = json.loads(raw) if raw else None
        except ValueError:
            return self.reply({"ok": False, "description": "invalid JSON"}, 400)
        method = url.path.rsplit("/", 1)[1]
        with lock:
            if method != "getUpdates":
                calls.append({"method": self.command, "path": url.path, "data": data, "time": time.time()})
            if fail["count"] and method != "getUpdates":
                fail["count"] -= 1
                return self.reply({"ok": False, "description": "mock failure"}, fail["status"])
        if url.path.startswith("/client/v4/"):
            return self.cloudflare(url, method, data)
        if method == "getUpdates":
            return self.get_updates(data)
        if method == "sendMessage" and data.get("parse_mode") == "HTML" and "<" in data["text"]:
            return self.reply({"ok": False, "description": "can't parse entities"}, 400)
        self.reply({"ok": True, "result": True})

    def get_updates(self, p):
        end = time.time() + p["timeout"]
        with lock:
            while True:
                if p.get("offset"):
                    updates[:] = [u for u in updates if u["update_id"] >= p["offset"]]
                left = end - time.time()
                if updates or left <= 0:
                    break
                lock.wait(left)
            res = list(updates)
        self.reply({"ok": True, "result": res})

    def cloudflare(self, url, method, data):
        with lock:
            if self.command == "GET":
                q = {k: v[0] for k, v in parse_qs(url.query).items()}
                res = [r for r in records if all(r[k] == q[k] for k in ("type", "name") if k in q)]
                return self.reply({"success": True, "result": res[:100]})
            if self.command == "POST":
                records.append({"id": f"new{len(records)}", **data})
            else:
                records[[r["id"] for r in records].index(method)].update(data)
        self.reply({"success": True})

    # qBittorrent, Transmission, Deluge: the login, session and port calls the client scripts make.
    def client_api(self, path, raw):
        if path.startswith("/transmission") and "X-Transmission-Session-Id" not in self.headers:
            return self.reply("<code>X-Transmission-Session-Id: xyz</code>", 409)
        if path == "/json" and json.loads(raw)["method"] == "auth.login":
            good = json.loads(raw)["params"] == ['p"w']
            return self.reply({"result": good}, cookie="_session_id=abc" if good else None)
        if path.endswith("/login"):
            return self.reply({}, cookie="SID=abc" if raw == "username=u%26&password=p%22w" else None)
        if not path.startswith("/transmission") and "abc" not in self.headers.get("Cookie", ""):
            return self.reply({}, 403)
        with lock:
            calls.append({"method": self.command, "path": path, "data": raw, "time": time.time()})
        self.reply({"result": True})

    def control(self, what, raw):
        with lock:
            if what == "calls":
                out = list(calls)
                calls.clear()
            elif what == "records":
                out = records
            elif what == "update":
                updates.append(json.loads(raw))
                lock.notify_all()
                out = {}
            else:
                fail.update(json.loads(raw))
                out = {}
        self.reply(out)


def main():
    ip, cert, key = sys.argv[1:4]
    tls = Server((ip, 8443), Api)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    tls.socket = ctx.wrap_socket(tls.socket, server_side=True)
    for s in (tls, Server((ip, 80), KeepAlive), Server((ip, 8081), Api)):
        threading.Thread(target=s.serve_forever, daemon=True).start()
    stun(ip)


if __name__ == "__main__":
    main()
