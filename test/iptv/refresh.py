#!/usr/bin/env python3
"""Exercise the streaming daemon with only loopback and generated media."""

import re
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Stream(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response_only(200)
        self.send_header("Content-Type", "video/mp2t")
        self.end_headers()
        try:
            for n in range(300):
                self.wfile.write(bytes([n % 256]) * 1316)
                time.sleep(0.05)
        except ConnectionError:
            pass


def publish(path, text):
    tmp = path.with_suffix(".new")
    tmp.write_text(text)
    tmp.replace(path)


def check(binary, directory, upstream):
    playlist = directory / "list.m3u"
    epg = directory / "guide.xml"
    log = directory / "worker.log"
    header = f'#EXTM3U x-tvg-url="{epg.as_uri()}"\n'
    data = header + f"#EXTINF:-1,Test\nhttp://127.0.0.1:{upstream}/stream\n"
    data += "".join(
        f"#EXTINF:-1,News{i}\nrtp://239.1.2.3:{5000 + i}\n" for i in range(210)
    )
    publish(playlist, data)
    publish(epg, "<tv>one</tv>")
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]

    def wait_for(path, marker):
        deadline = time.monotonic() + 6
        while time.monotonic() < deadline:
            client = HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                client.request("GET", path)
                response = client.getresponse()
                body = response.read()
                if response.status == 200 and marker in body:
                    return body
            except ConnectionError:
                pass
            finally:
                client.close()
            time.sleep(0.1)
        raise AssertionError(f"{path} did not publish {marker!r}")

    with (
        log.open("wb") as output,
        subprocess.Popen(
            [
                binary,
                "-C",
                "-v",
                "4",
                "-l",
                f"127.0.0.1:{port}",
                "-M",
                playlist.as_uri(),
                "-I",
                "1",
            ],
            stdout=output,
            stderr=subprocess.STDOUT,
        ) as daemon,
    ):
        stream = HTTPConnection("127.0.0.1", port, timeout=3)
        try:
            body = wait_for("/playlist.m3u", b"/Test")
            assert body.count(b"#EXTINF:") == 211 and b"/epg.xml" in body
            wait_for("/epg.xml", b"one")
            stream.request("GET", "/Test")
            response = stream.getresponse()
            assert response.status == 200 and response.read(1316) == bytes(1316)
            time.sleep(2.3)
            idle = log.read_text()
            print("Idle playlist parses:", idle.count("Parsing M3U content from:"))
            print("Idle guide hashes:", idle.count("EPG data cached:"))
            # Compare malloc request sizes, not resident memory or allocator rounding.
            size = int(re.search(r"transformed playlist \((\d+) bytes\)", idle)[1])
            base = f"http://127.0.0.1:{port}/".encode()
            marker = len(b"{BASE_URL}")
            count = body.count(base) - 1  # The guide URL is part of the header.
            original = 512 + size + (size // marker + 1) * len(base) + 1
            updated = 64 + len(base) + size + count * (len(base) - marker) + 1
            assert count == 211 and len(body) < updated < original
            print(f"Calculated playlist buffer: {original} -> {updated} bytes")
            publish(epg, "<tv>two</tv>")
            wait_for("/epg.xml", b"two")
            publish(playlist, data.replace("Test", "Next"))
            body = wait_for("/playlist.m3u", b"/Next")
            assert b"/Test" not in body
            publish(playlist, "#EXTM3U\n")
            time.sleep(2.3)
            assert wait_for("/playlist.m3u", b"/Next") == body
            assert response.read(1316 * 160) == b"".join(
                bytes([i]) * 1316 for i in range(1, 161)
            )
            assert (
                idle.count("Parsing M3U content from:")
                == idle.count("EPG data cached:")
                == 1
            )
            assert log.read_text().count("EPG data cached:") == 2
            for broken in [
                None,
                data + "#EXTINF:-1,Missing\n",
                "#EXTINF:-1,  \n/invalid\n",
                data + "\0",
            ]:
                if broken is None:
                    playlist.unlink()
                else:
                    publish(playlist, broken)
                time.sleep(1.3)
                assert wait_for("/playlist.m3u", b"/Next") == body
            publish(
                playlist, "﻿" + header + "#EXTINF:-1,Back\r\n\t\r\n/first\r\n/second\r\n"
            )
            recovered = wait_for("/playlist.m3u", b"Back")
            assert b"/first" in recovered and b"/second" in recovered
            publish(epg, "")
            time.sleep(1.3)
            wait_for("/epg.xml", b"two")
            publish(epg, "<tv>new</tv>")
            wait_for("/epg.xml", b"new")
            # Removing only the guide must invalidate a player's cached header.
            client = HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                client.request("GET", "/playlist.m3u")
                previous = client.getresponse()
                etag = previous.getheader("ETag")
                assert etag and b"x-tvg-url" in previous.read()
                publish(
                    playlist, "#EXTM3U\n#EXTINF:-1,Back\r\n\t\r\n/first\r\n/second\r\n"
                )
                wait_for("/playlist.m3u", b"#EXTM3U\n\n")
                client.request("GET", "/playlist.m3u", headers={"If-None-Match": etag})
                changed = client.getresponse()
                assert changed.status == 200 and changed.getheader("ETag") != etag
                assert b"x-tvg-url" not in changed.read()
                client.request("GET", "/epg.xml")
                assert client.getresponse().status == 404
            finally:
                client.close()
        except Exception:
            print(log.read_text()[-1000:], file=sys.stderr)
            raise
        finally:
            stream.close()
            daemon.terminate()


if __name__ == "__main__":
    with (
        tempfile.TemporaryDirectory() as tmp,
        ThreadingHTTPServer(("127.0.0.1", 0), Stream) as server,
    ):
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            check(sys.argv[1], Path(tmp), server.server_port)
        finally:
            server.shutdown()
    print("PASS: local M3U and EPG refresh, failure retention and continuous stream")
