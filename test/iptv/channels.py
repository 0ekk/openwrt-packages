#!/usr/bin/env python3
"""Check both import formats, status and atomic publication without a router."""

import fcntl
import json
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [
    str(ROOT / "test/iptv"),
    str(ROOT / "package/luci-app-iptv-channels/files/usr/share/iptv-channels"),
]
import iptv_channels as app
from upstream import ROWS, guide

PLAYLIST = (
    '#EXTM3U x-tvg-url="file:///ignored"\n'
    '#EXTINF:-1 group-title="News" catchup-source="rtsp://example.org/replay",Sample\n'
    "rtp://239.1.2.3:5000\nrtp://239.1.2.4:5001\n"
)
XML = '<tv><programme channel="1" start="20261213000000 +0800"><title>One</title></programme></tv>'


class Subscription(BaseHTTPRequestHandler):
    def do_GET(self):
        data = (XML if self.path.startswith("/guide") else PLAYLIST).encode()
        self.send_response_only(200)
        self.send_header("Content-Length", str(len(data) + int("short" in self.path)))
        self.end_headers()
        self.wfile.write(data)


def check(directory, url):
    app.INPUT = directory / "input"
    app.OUTPUT = directory / "output"
    app.RUN = directory / "run"
    app.INPUT.mkdir()
    config = {"channels": url + "/list", "guide": url + "/guide", "format": "m3u"}
    app.settings = lambda: config
    jobs = ["channels", "guide"]
    assert app.main(jobs) == 0
    playlist = app.OUTPUT / "sctv.m3u"
    epg = app.OUTPUT / "epg.xml"
    txt = app.OUTPUT / "sctv.txt"
    status = app.RUN / "status.json"
    assert epg.read_text() == XML and epg.as_uri() in playlist.read_text()
    assert (
        "ignored" not in playlist.read_text()
        and playlist.read_text().count("rtp://") == 2
    )
    assert "Sample,rtsp://example.org/replay#rtp://" in txt.read_text()
    paths = [playlist, epg, txt]
    before = [path.stat().st_ino for path in paths]
    assert all(path.stat().st_mode & 0o777 == 0o600 for path in [*paths, status])
    # An upgrade can leave identical outputs readable by other local users.
    app.OUTPUT.chmod(0o755)
    for path in paths:
        path.chmod(0o644)
    assert app.main(jobs) == 0 and before == [path.stat().st_ino for path in paths]
    assert app.OUTPUT.stat().st_mode & 0o777 == 0o700
    assert all(path.stat().st_mode & 0o777 == 0o600 for path in paths)
    with (app.RUN / "lock").open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert app.main(jobs) == 2
    config.update(channels=url + "/short", guide=url + "/guide?short")
    assert app.main(jobs) == 1
    assert all(
        v["state"] == "failed" and v["count"] == 1
        for v in json.loads(status.read_text()).values()
    )
    assert url not in status.read_text()
    local = app.INPUT / "channels"
    xml = app.INPUT / "guide"
    config.update(channels=str(local), guide=str(xml))
    for bad in [
        "",
        "#EXTM3U\n",
        PLAYLIST + "#EXTINF:-1,Lost\n",
        PLAYLIST + "garbage",
        PLAYLIST + "\x00",
    ]:
        local.write_text(bad)
        assert app.main(["channels"]) == 1
    for bad in ["<tv/>", XML[:-2], '<!DOCTYPE tv [<!ENTITY x "bad">]>' + XML]:
        xml.write_text(bad)
        assert app.main(["guide"]) == 1
    xml.write_text(XML.replace("One", "Two"))
    with patch.object(app.os, "fsync", side_effect=OSError("Disk error")):
        assert app.main(["guide"]) == 1
    assert before == [path.stat().st_ino for path in paths]
    assert not list(app.OUTPUT.glob(".*.new"))
    assert (
        app.main(jobs) == 1
        and "Two" in epg.read_text()
        and playlist.stat().st_ino == before[0]
    )
    config.update(channels=str(playlist))
    assert app.main(["channels"]) == 1

    config.update(
        format="sc",
        channels=str(local),
        guide=str(app.INPUT / "{id}.js"),
        proxy="http://example.org",
    )
    records = []
    for row in ROWS:
        fields = dict(zip(app.FIELDS, row, strict=True))
        fields["ChannelURL"] = "igmp://" + fields["ChannelURL"]
        records.append(",".join(f'{key}="{value}"' for key, value in fields.items()))
        (app.INPUT / (row[0] + ".js")).write_text(guide(2))
    local.write_text("\n".join(records))
    assert app.main(jobs) == 0
    data = playlist.read_text()
    assert (
        data.count("#EXTINF:") == 2
        and "?a=b&playseek=" in data
        and "&r2h-seek-mode=range(7200)" in data
    )
    assert "?fcc=192.0.2.1:1234&fec=1235" in data and 'tvg-id="1"' in data
    root = ElementTree.parse(epg).getroot()
    assert len(root.findall("channel")) == 2 and len(root.findall("programme")) == 4
    assert root.find("programme/title").text == "News & Weather 0"
    last = epg.read_bytes()
    (app.INPUT / "2.js").unlink()
    assert app.main(["guide"]) == 1 and epg.read_bytes() == last
    saved = directory / "previous"
    app.OUTPUT.rename(saved)
    saved.chmod(0o755)
    app.OUTPUT.symlink_to(saved)
    assert app.main(["channels"]) == 1 and saved.stat().st_mode & 0o777 == 0o755
    print(
        "PASS: IPTV inputs, filtering, playback tags, guide, permissions, locking and failure retention"
    )


if __name__ == "__main__":
    with (
        tempfile.TemporaryDirectory() as tmp,
        ThreadingHTTPServer(("127.0.0.1", 0), Subscription) as server,
    ):
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            check(Path(tmp), f"http://127.0.0.1:{server.server_port}")
        finally:
            server.shutdown()
