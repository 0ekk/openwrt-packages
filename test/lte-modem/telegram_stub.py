#!/usr/bin/env python3
"""Telegram Bot API stub for test/lte-modem. Usage: telegram_stub.py ADDRESS PORT DIR.
getUpdates serves DIR/updates (one JSON message object per line, taken whole) and waits up to 2 s for it;
every other call is appended to DIR/calls as "<method> <JSON body>". GET /ip answers the caller's address."""
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DIR = sys.argv[3]
next_id = 100


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        out = (self.client_address[0] + "\n").encode()
        self.send_response(200 if self.path == "/ip" else 404)
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def do_POST(self):
        global next_id
        method = self.path.rsplit("/", 1)[-1]
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        result = True
        if method == "getUpdates":
            result = []
            end = time.time() + min(body.get("timeout", 0), 2)
            path = os.path.join(DIR, "updates")
            while True:
                if os.path.exists(path):
                    with open(path) as f:
                        lines = f.read().splitlines()
                    os.remove(path)
                    for line in lines:
                        next_id += 1
                        result.append({"update_id": next_id, "message": json.loads(line)})
                if result or time.time() >= end:
                    break
                time.sleep(0.2)
        else:
            with open(os.path.join(DIR, "calls"), "a") as f:
                f.write(method + " " + json.dumps(body, ensure_ascii=False) + "\n")
            if method == "sendMessage":
                result = {"message_id": 1}
        out = json.dumps({"ok": True, "result": result}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *args):
        pass


ThreadingHTTPServer((sys.argv[1], int(sys.argv[2])), Handler).serve_forever()
