"""mitmweb addon of luci-app-mitmproxy: sends the traffic of the chosen devices to mitmproxy.

The init script loads it into mitmweb. rpcd writes state.json and sends SIGHUP after it or the settings
changed, and SIGUSR1 to clear the records; status.json is what the LuCI pages show.

Fails open: nftables forgets the devices HOLD seconds after the last renewal, so they get direct
connections again when this process dies or hangs. The WireGuard port closes the same way.
See docs/plans/2026-12-24-mitmproxy.md.
"""

import asyncio
import json
import os
import re
import secrets
import signal
import ssl
import subprocess
import syslog
import time
from collections import Counter
from pathlib import Path

import tornado.httpserver
from cryptography import x509
from cryptography.hazmat.primitives import serialization

from mitmproxy import ctx, version
from mitmproxy.addons import blocklist, maplocal, mapremote, modifyheaders
from mitmproxy.tools.web import app

RUN = Path("/var/run/mitmproxy")
SAVED = Path("/tmp/mitmproxy-captures")
TICK = 2
RENEW = 10
HOLD = 30
MB = 1024 * 1024

# Rule type: mitmproxy option, its parser, and the settings that make up its value after the filter.
RULES = {
    "block": ("block_list", blocklist.parse_spec, ["status"]),
    "header": ("modify_headers", lambda o: modifyheaders.parse_modify_spec(o, False), ["header", "value"]),
    "body": ("modify_body", lambda o: modifyheaders.parse_modify_spec(o, True), ["regex", "value"]),
    "map_remote": ("map_remote", mapremote.parse_map_remote_spec, ["url", "target"]),
    "map_local": ("map_local", maplocal.parse_map_local_spec, ["url", "file"]),
}

_set_default_headers = app.RequestHandler.set_default_headers


def set_default_headers(self):
    """Let LuCI show mitmweb in a frame.

    Pages of other sites still get nothing: the login cookie is SameSite=Strict.
    """
    _set_default_headers(self)
    self.clear_header("X-Frame-Options")


app.RequestHandler.set_default_headers = set_default_headers


def uci(config: str) -> list[dict]:
    p = subprocess.run(["ubus", "call", "uci", "get", json.dumps({"config": config})], capture_output=True)
    sections = json.loads(p.stdout)["values"].values() if p.returncode == 0 else []
    return sorted(sections, key=lambda s: s[".index"])


def host_regex(host: str) -> str:
    """The host itself and its subdomains, as mitmproxy matches them: host:port."""
    return rf"^(.+\.)?{re.escape(host.strip().lstrip('*.'))}:\d+$"


class Settings:
    def __init__(self):
        sections = uci("mitmproxy")
        named = {s[".name"]: s for s in sections}
        main, wg = named.get("main", {}), named.get("wireguard", {})
        self.errors = []

        def number(section, key, default, low, high):
            try:
                n = int(section.get(key, default))
            except ValueError:
                n = low - 1
            if low <= n <= high:
                return n
            self.errors.append(f"{key}: {section[key]} is not a number from {low} to {high}, using {default}")
            return default

        def values(key):
            value = main.get(key, [])
            return value.split() if isinstance(value, str) else value

        self.devices = [d for d in values("device") if re.fullmatch(r"([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", d)]
        self.ports = [int(p) for p in values("port") if p.isdigit() and 0 < int(p) < 65536] or [80, 443]
        self.proxy_port = number(main, "proxy_port", 18080, 1, 65535)
        self.tls_port = number(main, "web_tls_port", 18082, 1, 65535)
        self.max_flows = number(main, "max_flows", 2000, 10, 100000)
        self.max_bytes = number(main, "max_memory", 100, 10, 10000) * MB
        self.save = main.get("save", "flows")
        self.auto_bypass = main.get("auto_bypass", "1") == "1"
        self.wireguard = wg.get("enabled") == "1"
        self.wg_port = number(wg, "port", 51830, 1, 65535)
        self.endpoint = wg.get("endpoint", "")

        allow = values("allow_host")
        self.options = {
            # mitm.it is mitmproxy's own page with the certificate.
            "allow_hosts": [host_regex(h) for h in [*allow, "mitm.it"]] if allow else [],
            "ignore_hosts": [host_regex(h) for h in values("ignore_host")],
            **{option: [] for option, _, _ in RULES.values()},
        }
        for s in sections:
            if s[".type"] == "rule" and s.get("enabled", "1") == "1":
                self.add_rule(s)

    def add_rule(self, s: dict):
        if s.get("type") not in RULES:
            return
        option, parse, keys = RULES[s["type"]]
        # The first character separates the parts: this one cannot be typed into a form.
        parts = [s["filter"]] if s.get("filter") else []
        value = "".join("\x1f" + p for p in [*parts, *(s.get(k, "") for k in keys)])
        try:
            parse(value)
        except ValueError as e:
            self.errors.append(f"Rule {s.get('name') or s['.name']} is not used: {e}".replace("\x1f", " "))
        else:
            self.options[option].append(value)

    def modes(self, capture: bool) -> list[str]:
        wg = [f"wireguard@{self.wg_port}"] if capture and self.wireguard else []
        return [f"transparent@{self.proxy_port}", *wg]


async def nft(rules: str) -> str:
    """Load rules in one transaction, return the error text."""
    p = await asyncio.create_subprocess_exec(
        "nft", "-f", "-", stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE
    )
    _, err = await p.communicate(rules.encode())
    return err.decode() or f"nft: exit status {p.returncode}" if p.returncode else ""


def messages(flow) -> list:
    """WebSocket or raw TCP/UDP messages."""
    websocket = getattr(flow, "websocket", None)
    return websocket.messages if websocket else getattr(flow, "messages", [])


def size(flow) -> int:
    bodies = [getattr(getattr(flow, k, None), "raw_content", None) or b"" for k in ("request", "response")]
    return 2000 + sum(map(len, bodies)) + sum(len(m.content) for m in messages(flow))


def tls_context(cert: str, key: str) -> ssl.SSLContext:
    """LuCI's certificate. The one that OpenWrt makes for uhttpd is in DER, which the ssl module cannot load."""
    context = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
    if Path(cert).read_bytes().startswith(b"-----BEGIN"):
        context.load_cert_chain(cert, key)
        return context
    pem = RUN / "tls.pem"
    pem.touch(mode=0o600)
    try:
        encoding = serialization.Encoding.PEM
        pem.write_bytes(
            serialization.load_der_private_key(Path(key).read_bytes(), None).private_bytes(
                encoding, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
            )
            + x509.load_der_x509_certificate(Path(cert).read_bytes()).public_bytes(encoding)
        )
        context.load_cert_chain(pem)
    finally:
        pem.unlink()
    return context


def phone_conf(conf: str, endpoint: str, port: int) -> str:
    """mitmproxy's client configuration with the public address, and IPv6 so that it does not go around the tunnel."""
    if endpoint.count(":") > 1 and not endpoint.startswith("["):
        endpoint = f"[{endpoint}]"
    if not re.search(r"(^[^:]+|\]):\d+$", endpoint):
        endpoint = f"{endpoint}:{port}"
    conf = conf.replace("Address = 10.0.0.1/32", "Address = 10.0.0.1/32, fd00::1/128\nMTU = 1280")
    conf = conf.replace("AllowedIPs = 0.0.0.0/0", "AllowedIPs = 0.0.0.0/0, ::/0")
    return re.sub(r"Endpoint = .*", lambda _: f"Endpoint = {endpoint}", conf)


class Capture:
    def __init__(self):
        self.settings = None
        self.active = False
        self.until = 0
        self.changed = True
        self.wake = asyncio.Event()
        self.renewed = 0.0
        self.token = secrets.token_hex(16)
        self.tls_server = None
        self.tls_port = 0
        self.errors = []
        self.tls_error = []
        self.clients = Counter()
        self.failed = Counter()
        self.bypassed = {}

    # mitmproxy events

    def load(self, loader):
        # When the router runs out of memory, this process goes first.
        Path("/proc/self/oom_score_adj").write_text("1000")

    def running(self):
        ctx.options.update(web_password=self.token)
        loop = asyncio.get_running_loop()
        loop.add_signal_handler(signal.SIGHUP, self.reload)
        loop.add_signal_handler(signal.SIGUSR1, self.clear)
        self.task = asyncio.create_task(self.run())

    def done(self):
        if self.active:
            self.save()

    def client_connected(self, client):
        self.clients[client.peername[0]] += 1

    def client_disconnected(self, client):
        self.clients -= Counter([client.peername[0]])

    def tls_clienthello(self, data):
        if (data.context.client.peername[0], data.client_hello.sni) in self.bypassed:
            data.ignore_connection = True

    def tls_established_client(self, data):
        self.failed.pop((data.context.client.peername[0], data.conn.sni), None)

    def tls_failed_client(self, data):
        """A client that does not accept our certificate for a host twice in a row gets the real one."""
        key = (data.context.client.peername[0], data.conn.sni)
        if not self.settings or not self.settings.auto_bypass or not key[1]:
            return
        # Chrome tries HTTPS first, before the certificate is installed. A bypass would lead to the real mitm.it,
        # which says that the traffic does not go through mitmproxy.
        if key[1] == "mitm.it":
            return
        if data.conn.error == "connection closed early":
            return
        self.failed[key] += 1
        if self.failed[key] >= 2:
            self.bypassed[key] = time.time()

    # Requests from rpcd

    def reload(self):
        self.changed = True
        self.wake.set()

    def clear(self):
        ctx.master.commands.call("view.clear")
        self.end_bypass()
        self.wake.set()

    def end_bypass(self):
        """Try every host again. Open direct connections are closed: a browser would go on using them."""
        for handler in list(ctx.master.addons.get("proxyserver").connections.values()):
            client = handler.client
            direct = (client.peername[0], client.sni) in self.bypassed and not client.tls_established
            if direct and client in handler.transports:
                handler.close_connection(client)
        self.failed.clear()
        self.bypassed.clear()

    # The capture

    async def run(self):
        while True:
            try:
                if self.changed:
                    self.changed = False
                    await self.apply()
                await self.tick()
            except Exception as e:
                self.errors.append(f"{type(e).__name__}: {e}")
                del self.errors[:-5]
                syslog.syslog(syslog.LOG_ERR, f"mitmproxy: {type(e).__name__}: {e}")
            self.write_status()
            try:
                await asyncio.wait_for(self.wake.wait(), TICK)
            except TimeoutError:
                pass
            self.wake.clear()

    async def apply(self):
        self.settings = s = Settings()
        self.errors = s.errors
        self.listen_tls()
        try:
            state = json.loads((RUN / "state.json").read_text())
        except (OSError, ValueError):
            state = {}
        until = state.get("until", 0)
        capture = bool(state.get("capture")) and not 0 < until <= time.time()
        ctx.options.update(**s.options)
        if capture:
            await self.start(until)
        elif self.active:
            await self.stop()
        else:
            ctx.options.update(mode=s.modes(False))

    async def tick(self):
        if self.active and 0 < self.until <= time.time():
            await self.stop()
        self.trim()
        if self.active and time.monotonic() - self.renewed >= RENEW:
            await self.renew()

    async def start(self, until: int):
        s = self.settings
        if not self.active:
            self.end_bypass()
        ctx.options.update(mode=s.modes(True))
        # Every rule names the devices: "ether saddr" never matches on interfaces without MAC
        # addresses, so a rule for "all others" would miss the traffic from a PPPoE WAN.
        ports = ", ".join(map(str, s.ports))
        error = await nft(f"""
            table inet mitmproxy
            delete table inet mitmproxy
            table inet mitmproxy {{
                set clients {{
                    type ether_addr
                    flags timeout
                }}
                chain prerouting {{
                    type nat hook prerouting priority dstnat - 5; policy accept;
                    ether saddr @clients tcp dport {{ {ports} }} fib daddr type != local counter redirect to :{s.proxy_port}
                }}
                chain forward {{
                    type filter hook forward priority filter - 5; policy accept;
                    ether saddr @clients udp dport 443 counter reject
                }}
            }}
            """)
        if error:
            raise RuntimeError(error)
        await self.renew()
        self.until = until
        if not self.active:
            self.active = True
            syslog.syslog(f"mitmproxy: capture of {len(s.devices)} devices started")

    async def renew(self):
        s = self.settings
        if s.devices:
            elements = ", ".join(f"{d} timeout {HOLD}s" for d in s.devices)
            error = await nft(f"flush set inet mitmproxy clients\nadd element inet mitmproxy clients {{ {elements} }}")
            if error:
                raise RuntimeError(error)
        await self.open_ports()
        self.renewed = time.monotonic()

    async def open_ports(self):
        """Let WireGuard in, and captured connections past fw4's SYN limit: 25 per second for the whole router."""
        s = self.settings
        wg = f"add element inet fw4 mitmproxy_udp {{ {s.wg_port} timeout {HOLD}s }}" if s.wireguard else ""
        elements = f"""
            flush set inet fw4 mitmproxy_tcp
            flush set inet fw4 mitmproxy_udp
            add element inet fw4 mitmproxy_tcp {{ {s.proxy_port} timeout {HOLD}s }}
            {wg}
            """
        # The second command fails when the firewall is off: then nothing is limited or closed.
        if not await nft(elements) or await nft("list chain inet fw4 input"):
            return
        # fw4 reads our files in /usr/share/nftables.d at its next reload. Until then the same lines go
        # into the running ruleset: a reload only for this would disturb other firewall users.
        error = await nft(f"""
            add set inet fw4 mitmproxy_tcp {{ type inet_service; flags timeout; }}
            add set inet fw4 mitmproxy_udp {{ type inet_service; flags timeout; }}
            insert rule inet fw4 input ct status dnat tcp dport @mitmproxy_tcp counter accept
            insert rule inet fw4 input udp dport @mitmproxy_udp counter accept
            {elements}
            """)
        if error:
            raise RuntimeError(error)

    async def stop(self):
        self.active = False
        self.until = 0
        await nft("table inet mitmproxy\ndelete table inet mitmproxy")
        await nft("flush set inet fw4 mitmproxy_tcp\nflush set inet fw4 mitmproxy_udp")
        ctx.options.update(mode=self.settings.modes(False))
        write_json(RUN / "state.json", {"capture": False})
        syslog.syslog("mitmproxy: capture stopped")
        self.save()

    def flows(self) -> list:
        return ctx.master.commands.call("view.flows.resolve", "@all")

    def trim(self):
        """Drop the oldest records until the rest fits the limits. A live connection only loses old messages."""
        flows = self.flows()
        sizes = [size(f) for f in flows]
        count, total = len(flows), sum(sizes)
        drop = []
        for flow, n in zip(flows, sizes):
            if count <= self.settings.max_flows and total <= self.settings.max_bytes:
                break
            if flow.live:
                del messages(flow)[:-20]
                total += size(flow) - n
            else:
                drop.append(flow)
                count -= 1
                total -= n
        if drop:
            ctx.master.commands.call("view.flows.remove", drop)

    def save(self):
        flows = self.flows()
        if self.settings.save not in ("flows", "har") or not flows:
            return
        SAVED.mkdir(mode=0o700, exist_ok=True)
        path = SAVED / time.strftime(f"capture-%Y%m%d-%H%M%S.{self.settings.save}")
        ctx.master.commands.call("save.har" if self.settings.save == "har" else "save.file", flows, str(path))
        # The directory is in RAM: keep the newest files, at most ten and twice the limit for records.
        total = 0
        for i, old in enumerate(sorted(SAVED.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True)):
            total += old.stat().st_size
            if i and (i >= 10 or total > 2 * self.settings.max_bytes):
                old.unlink()

    def listen_tls(self):
        """mitmweb over HTTPS with LuCI's certificate: a page loaded over HTTPS cannot show an HTTP frame."""
        if self.tls_server:
            return
        try:
            main = next(s for s in uci("uhttpd") if s[".name"] == "main")
            server = tornado.httpserver.HTTPServer(ctx.master.app, ssl_options=tls_context(main["cert"], main["key"]))
            server.listen(self.settings.tls_port)
        except (StopIteration, KeyError, OSError, ValueError) as e:
            self.tls_error = [f"No HTTPS for mitmweb: {type(e).__name__}: {e}"]
        else:
            self.tls_server, self.tls_port, self.tls_error = server, self.settings.tls_port, []

    def write_status(self):
        flows = self.flows()
        servers = [s.to_json() for s in ctx.master.addons.get("proxyserver").servers]
        failed = [f"{s['full_spec']}: {s['last_exception']}" for s in servers if s["last_exception"]]
        conf = next((s["wireguard_conf"] for s in servers if s.get("wireguard_conf")), None)
        write_json(RUN / "status.json", {
            "pid": os.getpid(),
            "capture": self.active,
            "left": max(0, int(self.until - time.time())) if self.until else None,
            "flows": len(flows),
            "clients": len(self.clients),
            "rss": int(Path("/proc/self/statm").read_text().split()[1]) * os.sysconf("SC_PAGE_SIZE"),
            "version": version.VERSION,
            "web_port": ctx.options.web_port,
            "web_tls_port": self.tls_port,
            "token": self.token,
            "errors": [*self.errors, *self.tls_error, *failed],
            "bypassed": [{"client": c, "host": h} for c, h in self.bypassed],
            "wireguard": phone_conf(conf, self.settings.endpoint, self.settings.wg_port)
            if conf and self.settings.endpoint else None,
        })


def write_json(path: Path, value):
    new = path.with_suffix(".new")
    new.write_text(json.dumps(value))
    new.rename(path)


addons = [Capture()]
