#!/usr/bin/python3
# SPDX-License-Identifier: MIT
"""One-shot feed publisher. Conversion rules from sciptv-channels v1.2.5."""

import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from http.client import HTTPException
from ipaddress import IPv4Address
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import urlopen
from xml.parsers import expat
from xml.sax.saxutils import escape

INPUT = Path("/etc/iptv-channels/input")
OUTPUT = INPUT.parent / "output"
RUN = Path("/var/run/iptv-channels")
CHUNK = 65536
MIB = 1024 * 1024


def require(condition):
    if not condition:
        raise ValueError("Invalid or empty feed")


def source(location):
    if location.startswith("/"):
        path = Path(location).resolve()
        require(path.is_relative_to(INPUT.resolve()) and path.is_file())
        return path.open("rb")
    url = urlsplit(location)
    require(url.scheme in ("http", "https") and url.hostname and not url.username)
    response = urlopen(location, timeout=15)
    if response.status != 200:
        response.close()
        raise ValueError("Incomplete download")
    return response


def read_text(location):
    with source(location) as stream:
        data = stream.read(4 * MIB + 1)
        require(len(data) <= 4 * MIB and getattr(stream, "length", None) in (None, 0))
        return data.decode("utf-8-sig")


def m3u_entries(text):
    lines = iter(text.splitlines())
    require(next(lines, "").split()[:1] == ["#EXTM3U"])
    name = group = catchup = None
    pending = False
    for raw in lines:
        line = raw.strip()
        require(len(line.encode()) < 4096 and "\x00" not in line)
        if not line:
            continue
        if line.startswith("#EXTINF:"):
            require(not pending)
            meta, sep, name = line.rpartition(",")
            name = name.strip()
            require(sep and name)
            attrs = dict(re.findall(r'([\w-]+)="([^"]*)"', meta))
            group = attrs.get("group-title", "Other")
            catchup = attrs.get("catchup-source")
            pending = True
        elif line.startswith("#"):
            require(not line.startswith("#EXTM3U"))
            continue
        else:
            require(name and re.match(r"^(?:rtp|udp|rtsp|https?)://[^\s/]", line))
            yield group, name, meta if pending else None, line, catchup
            pending = False
    require(not pending)


# Preserve the service's category labels and filter markers verbatim.
GROUPS = ("央视频道", "卫视频道", "数字频道", "其他频道")
FIELDS = (
    "ChannelID",
    "ChannelName",
    "UserChannelID",
    "ChannelURL",
    "TimeShift",
    "TimeShiftLength",
    "TimeShiftURL",
    "FCCEnable",
    "ChannelFCCIP",
    "ChannelFCCPort",
    "ChannelFECPort",
)


def port(number):
    require(number.isdecimal() and 0 < int(number) <= 65535)
    return number


def sc_entries(text, proxy):
    require(re.fullmatch(r'https?://[^/\s"?#@]+', proxy))
    channels = {}
    groups = {group: [] for group in GROUPS}
    for record in re.split(r'\bChannelID="', text)[1:]:
        fields = dict(re.findall(r'(\w+)="([^"\r\n]*)"', 'ChannelID="' + record))
        cid, name, _, live, shift, length, replay, fcc, address, fcc_port, fec = (
            fields[k] for k in FIELDS
        )
        if "画中画" in name or "单音轨" in name:
            continue
        require(cid.isdecimal() and name.strip() and live.startswith("igmp://"))
        if name == "CCTV-少儿高清":
            name = "CCTV-14高清"
        host, number = live[7:].split(":")
        require(IPv4Address(host).is_multicast)
        url = f"{proxy}/rtp/{host}:{port(number)}"
        params = []
        if fcc == "2":
            params.append(f"fcc={IPv4Address(address)}:{port(fcc_port)}")
        if fec and fec != "0":
            params.append("fec=" + port(fec))
        if params:
            url += "?" + "&".join(params)
        group = GROUPS[3]
        if any(marker in name for marker in ("CCTV", "CHC", "CGTN")):
            group = GROUPS[0]
        elif "卫视" in name:
            group = GROUPS[1]
        elif "专区" in name:
            group = GROUPS[2]
        meta = f'#EXTINF:-1 group-title="{group}" tvg-id="{cid}"'
        catchup = None
        if shift == "1":
            require(re.fullmatch(r'rtsp://[^\s"]+', replay) and length.isdecimal())
            catchup = proxy + "/rtsp/" + replay[7:] + ("&" if "?" in replay else "?")
            catchup += "playseek=${(b)yyyyMMddHHmmss}-${(e)yyyyMMddHHmmss}"
            catchup += f"&r2h-seek-mode=range({length})"
            meta += f' catchup="default" catchup-source="{catchup}"'
        channels[cid] = name
        groups[group].append((group, name, meta, url, catchup))
    require(channels)
    return channels, (entry for group in groups.values() for entry in group)


def write_lists(directory, entries, guide):
    count = 0
    previous = None
    with (
        (directory / "sctv.m3u").open("w", encoding="utf-8") as playlist,
        (directory / "sctv.txt").open("w", encoding="utf-8") as txt,
    ):
        playlist.write(
            f'#EXTM3U x-tvg-url="{(OUTPUT / "epg.xml").as_uri()}"\n'
            if guide
            else "#EXTM3U\n"
        )
        for group, name, meta, url, catchup in entries:
            if group != previous:
                txt.write(f"{group},#genre#\n")
                previous = group
            if meta:
                line = f"{meta},{name}"
                require(len(line.encode()) < 4096 and "\x00" not in line)
                playlist.write(line + "\n")
                count += 1
            playlist.write(url + "\n")
            txt.write(f"{name}," + (catchup + "#" if catchup else "") + url + "\n")
    require(count and (directory / "sctv.m3u").stat().st_size <= 20 * MIB)
    return count


def programmes(page):
    match = re.search(r"parent\.jsonBackLookStr\s*=\s*(\[.*?\]);", page, re.DOTALL)
    require(match)
    days, groups, *_ = json.loads(match[1])
    require(isinstance(days, list) and isinstance(groups, list))
    for index, items in enumerate(groups):
        day = days[index] if index < len(days) else {}
        if day.get("index", day.get("dateIndex", 0)) not in (0, 1):
            continue
        for item in items:
            begin, end = item["beginTimeFormat"], item["endTimeFormat"]
            for stamp in (begin, end):
                require(re.fullmatch("[0-9]{14}", stamp))
                datetime.fromisoformat(stamp[:8] + "T" + stamp[8:])
            require(begin < end)
            yield begin, end, escape(item.get("programName") or "Untitled")


def write_guide(stream, channels, fetch):
    stream.write('<?xml version="1.0" encoding="UTF-8"?>\n<tv>\n')
    for cid, name in channels.items():
        stream.write(
            f'  <channel id="{cid}"><display-name lang="zh">{escape(name)}</display-name></channel>\n'
        )
    count = 0
    for cid in channels:
        for begin, end, title in programmes(fetch(cid)):
            stream.write(
                f'  <programme channel="{cid}" start="{begin} +0800" stop="{end} +0800">\n'
                f'    <title lang="zh">{title}</title>\n  </programme>\n'
            )
            count += 1
        require(stream.tell() <= 32 * MIB)
    require(count)
    stream.write("</tv>\n")
    return count


def validate_guide(stream, output=None):
    depth = count = 0

    def start(tag, attrs):
        nonlocal depth, count
        if depth == 0:
            require(tag == "tv")
        elif depth == 1 and tag == "programme":
            require(attrs.get("channel") and attrs.get("start"))
            count += 1
        depth += 1

    def end(tag):
        nonlocal depth
        depth -= 1

    parser = expat.ParserCreate()
    parser.StartElementHandler = start
    parser.EndElementHandler = end
    parser.EntityDeclHandler = lambda *args: require(False)
    total = 0
    while block := stream.read(CHUNK):
        total += len(block)
        require(total <= 32 * MIB)
        parser.Parse(block, False)
        if output:
            output.write(block)
    parser.Parse(b"", True)
    require(count and getattr(stream, "length", None) in (None, 0))
    return count


def publish(path, target):
    # Stage on tmpfs. Compare in bounded chunks before touching flash.
    if (
        not target.is_symlink()
        and target.is_file()
        and path.stat().st_size == target.stat().st_size
    ):
        with path.open("rb") as new, target.open("rb") as old:
            if all(
                block == old.read(CHUNK) for block in iter(lambda: new.read(CHUNK), b"")
            ):
                if os.fstat(old.fileno()).st_mode & 0o777 != 0o600:
                    os.fchmod(old.fileno(), 0o600)
                return
    temp = target.with_name("." + target.name + ".new")
    temp.unlink(missing_ok=True)
    try:
        with temp.open("xb") as dst, path.open("rb") as src:
            shutil.copyfileobj(src, dst, CHUNK)
            dst.flush()
            os.fsync(dst.fileno())
        temp.replace(target)
    finally:
        temp.unlink(missing_ok=True)


def update(config, job, stage, channels):
    guide = config.get("guide")
    per_channel = guide and "{id}" in guide
    if job == "channels" or (per_channel and not channels):
        text = read_text(config["channels"])
        if config.get("format") == "sc":
            names, entries = sc_entries(text, config["proxy"].rstrip("/"))
            channels.update(names)
        else:
            require(not per_channel)
            entries = m3u_entries(text)
        if job == "channels":
            count = write_lists(stage, entries, guide)
            for name in ("sctv.txt", "sctv.m3u"):
                publish(stage / name, OUTPUT / name)
            return count
    require(guide)
    path = stage / "epg.xml"
    if per_channel:
        with path.open("w", encoding="utf-8") as stream:
            write_guide(
                stream, channels, lambda cid: read_text(guide.replace("{id}", cid))
            )
        with path.open("rb") as stream:
            count = validate_guide(stream)
    else:
        with source(guide) as stream, path.open("wb") as output:
            count = validate_guide(stream, output)
    publish(path, OUTPUT / path.name)
    return count


def settings():
    config = {}
    for key in ("format", "channels", "guide", "proxy"):
        value = subprocess.run(
            ["uci", "-q", "get", "iptv-channels.feeds." + key],
            check=False,
            capture_output=True,
            timeout=5,
            text=True,
        )
        config[key] = value.stdout.strip() if value.returncode == 0 else ""
    return config


def main(jobs):
    os.umask(0o077)
    RUN.mkdir(mode=0o700, exist_ok=True)
    with (RUN / "lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return 2
        config = settings()
        channels = {}
        status = RUN / "status.json"
        state = json.loads(status.read_text()) if status.exists() else {}
        failed = False
        for job in jobs:
            require(job in ("channels", "guide"))
            if job == "guide" and not config["guide"] and len(jobs) > 1:
                continue
            result = state.setdefault(job, {})
            result.update(state="running", time=int(time.time()))
            save(status, state)
            try:
                OUTPUT.mkdir(mode=0o700, parents=True, exist_ok=True)
                require(not OUTPUT.is_symlink())
                if OUTPUT.stat().st_mode & 0o777 != 0o700:
                    OUTPUT.chmod(0o700)
                with tempfile.TemporaryDirectory(dir=RUN) as directory:
                    count = update(config, job, Path(directory), channels)
                result.update(state="ok", count=count, success=int(time.time()))
            except (
                OSError,
                HTTPException,
                ValueError,
                LookupError,
                AttributeError,
                TypeError,
                expat.ExpatError,
            ):
                # Exception strings can contain subscription URLs or response fragments.
                failed = True
                result.update(state="failed")
            save(status, state)
        return int(failed)


def save(status, state):
    temp = status.with_suffix(".new")
    temp.write_text(json.dumps(state))
    temp.replace(status)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:] or ["channels", "guide"]))
    except (OSError, subprocess.TimeoutExpired, ValueError):
        sys.exit("IPTV update failed")
