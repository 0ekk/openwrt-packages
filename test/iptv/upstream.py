#!/usr/bin/env python3
"""Pin the v1.2.5 converters and measure the same XMLTV workload in both versions."""

import ast
import hashlib
import json
import logging
import os
import re
import resource
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

ROWS = [
    (
        "1",
        "CCTV News",
        "11",
        "239.1.2.3:5000",
        "1",
        "7200",
        "rtsp://example.org/replay?a=b",
        "2",
        "192.0.2.1",
        "1234",
        "1235",
    ),
    ("2", "Test", "12", "239.1.2.4:5000", "0", "0", "", "0", "", "", "0"),
    ("3", "Test画中画", "13", "239.1.2.5:5000", "0", "0", "", "0", "", "", "0"),
]


def guide(count):
    items = [
        {
            "beginTimeFormat": "20261213000000",
            "endTimeFormat": "20261213003000",
            "programName": f"News & Weather {i}",
        }
        for i in range(count)
    ]
    return (
        "parent.jsonBackLookStr = "
        + json.dumps([[{"index": 0}, {"index": 2}], [items, items[:1]]])
        + ";"
    )


def original(source, directory):
    # Load only the pure conversion functions from a verified checkout, without startup side effects.
    names = {
        "process_channel_data",
        "format_xmltv_time",
        "process_epg_data",
        "write_epg_file",
    }
    content = source.read_bytes()
    if (
        hashlib.sha256(content).hexdigest()
        != "ad278d150c82b44815a79864c0f997e78a20573e1db2a53163e9fe16e9e03445"
    ):
        raise ValueError("Expected sciptv-channels v1.2.5")
    tree = ast.parse(content)
    tree.body = [
        n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names
    ]
    scope = {
        "os": os,
        "json": json,
        "re": re,
        "datetime": datetime,
        "logger": logging.getLogger(),
        "OUT_DIR": directory,
        "RTP2HTTPD": "http://example.org",
    }
    code = compile(
        "from __future__ import annotations\n" + ast.unparse(tree), str(source), "exec"
    )
    exec(code, scope)  # noqa: S102 - pinned file and selected converters only
    assert scope["process_channel_data"](ROWS) == {
        "1": ["CCTV News", "11"],
        "2": ["Test", "12"],
    }
    data = (directory / "sctv.m3u").read_text()
    assert (
        data.count("#EXTINF:") == 2
        and "?a=b&playseek=" in data
        and "&r2h-seek-mode=range(7200)" in data
    )
    assert "?fcc=192.0.2.1:1234&fec=1235" in data
    return scope


if __name__ == "__main__":
    channels = {str(i): f"Channel {i}" for i in range(211)}
    page = guide(192)
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp)
        sys.path.insert(
            0,
            str(
                Path(__file__).resolve().parents[2]
                / "package/luci-app-iptv-channels/files/usr/share/iptv-channels"
            ),
        )
        import iptv_channels

        scope = original(Path(sys.argv[1]), out) if len(sys.argv) > 1 else None
        started = time.process_time()
        if scope:
            info = {k: [v, k] for k, v in channels.items()}
            programs = {
                k: scope["process_epg_data"](k, v, page) for k, v in info.items()
            }
            scope["write_epg_file"](info, programs)
        else:
            with (out / "epg.xml").open("w") as stream:
                iptv_channels.write_guide(stream, channels, lambda _: page)
        cpu = time.process_time() - started
        rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        with (out / "epg.xml").open() as stream:
            assert sum("<programme " in line for line in stream) == 211 * 192
        print(f"40512 programmes, peak RSS {rss} KiB, CPU {cpu:.3f} s")
