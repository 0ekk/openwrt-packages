# mitmproxy packages: capture of chosen devices in LuCI

## Rationale

The user wants to read the HTTPS traffic of a phone or computer on the LAN in the router's web interface, with mitmweb
inside a LuCI page. OpenWrt has no mitmproxy package. Checked on 2026-12-24:

- PyPI has musl wheels for Python 3.13 on x86_64 for every compiled dependency of mitmproxy 12.3.2 except `mitmproxy-rs`
  and `mitmproxy-linux`.
- OpenWrt 25.12.5 packages some of the dependencies, in versions that mitmproxy does not accept (for example
  `python3-tornado` 6.3.3 and `python3-pyopenssl` 23.3.0).
- Two LuCI apps exist. `spxvszero/luci-app-mitmproxy` runs the Docker image, targets 24.10 with opkg and links to mitmweb
  instead of showing it. `infinity-avenir/luci-app-mitmproxy` has its own traffic view and packages for ARM only.
- mitmweb cannot be framed as it is: it sends `X-Frame-Options: DENY`.

## Decisions

| Topic | Decision | Why |
|---|---|---|
| Runtime | Native package `mitmproxy`, separate from the noarch `luci-app-mitmproxy` | User's choice over the Docker image: no Docker, signed and upgraded like the rest of the feed |
| Dependencies | A private copy in `/usr/lib/mitmproxy`, from wheels pinned by sha256 in `wheels.list` (written by `wheels.sh`) | Does not touch or depend on OpenWrt's Python packages. Only `python3` (>= 3.13, < 3.14) is shared: four of the wheels are built for exactly that version |
| mitmproxy_rs | Built from the PyPI source with a pinned Rust release and the SDK's compiler. `Cargo.lock` may lose entries but not gain checksums | No musl wheel. The source archive lacks two workspace members, so `cargo --locked` refuses its own lock file |
| Stand-ins | `mitmproxy_linux` (imported by mitmproxy_rs) and `webbrowser` (left out of OpenWrt's Python) | mitmweb does not start without them. The local capture mode, which needs an eBPF build with nightly Rust, is left out |
| Bytecode | Not in the package: Python writes it at the first start, prerm removes it | The build host may have another Python version |
| Choice of devices | By MAC address, in nftables, on every interface | Covers IPv4 and all IPv6 addresses of a device, and works on a router without Wi-Fi, where a capture SSID is not possible |
| Rules match positively | `ether saddr @clients ... redirect`, never "others return" | `ether` matches never apply on interfaces without MAC addresses: with a negative rule, forwarded traffic from a PPPoE WAN would be redirected too |
| Fail open | The elements of the nftables set live 30 s and the addon renews them every 10 s. The WireGuard port is held open the same way | A crash, a hang or an OOM kill must not take a device offline. No separate watchdog |
| Process control | procd runs mitmweb. rpcd writes `state.json` and sends SIGHUP (apply) or SIGUSR1 (clear). The addon writes `status.json` with its PID, and rpcd ignores the file of another process | One owner of the capture state: the addon. The PID check came from the lab: the file of the previous run made a starting process look ready |
| Start | Only on request, never at boot; no `START` in the init script. Default limit 60 minutes | A forgotten capture keeps decrypting traffic and holds memory |
| Frame | The addon removes `X-Frame-Options` from mitmweb's answers | Another site that frames mitmweb gets the login page only: the cookie is `SameSite=Strict` |
| HTTPS | The addon opens a second listener with uhttpd's certificate (converted when it is DER, as OpenWrt's own is) | A page loaded over HTTPS cannot show an HTTP frame |
| Access | A new random token for every process, handed out by rpcd in the write scope of the ACL. fw4 closes the ports on the WAN | mitmweb can run commands on the router, so read-only LuCI users get nothing |
| Memory | At most 2000 records and 100 MB of contents, oldest dropped first; bodies over 5 MB are streamed; `oom_score_adj` 1000 | mitmproxy 12.3.2 keeps everything, and a router has other services to keep running |
| Automatic bypass | Two rejected handshakes in a row for a client and host, then `ignore_connection` until Clear or the next start. Never for `mitm.it` | Apps with pinned certificates keep working. One failure is not enough: clients also drop connections for other reasons |
| Rules | UCI sections turned into mitmproxy options with 0x1f as the separator; each is parsed first, a broken one is skipped and reported | mitmweb cannot save its options. Any printable separator could occur in a value |
| Upstream trust | The router's CA bundle | Includes roots that the user added |
| WireGuard | mitmproxy's own mode, only during a capture. The port is an element of a set in fw4's table; until fw4 has read the package's nftables.d files, the addon inserts the same lines | No fw4 reload for a capture. IPv6 is added to the client configuration, otherwise it goes around the tunnel |
| SYN limit | Redirected connections to the proxy port are accepted before fw4's SYN limit, only with `ct status dnat`. The port is a timed set element like the WireGuard port | They end on the router, so they count towards fw4's 25 new connections per second, which LuCI and SSH share |
| Saved captures | `/tmp/mitmproxy-captures`, at most ten files and twice the record limit | Sensitive data stays off the flash |

## Limits

- x86_64 only, as the rest of the compiled packages here.
- Writing a HAR file blocks mitmproxy for the time it takes. The redirect is already off then.
- A device in a firewall zone whose input policy is not ACCEPT cannot reach the proxy port: its web connections fail during a
  capture.
- `max_memory` counts recorded contents, not the memory of the process.

## Upgrade mitmproxy

1. `package/mitmproxy/wheels.sh <version>` rewrites `wheels.list` and prints the required mitmproxy_rs version.
2. Set `PKG_VERSION`, `RS_VERSION` and `PKG_HASH` in the Makefile; raise the Rust release if `rust-version` in the source
   asks for it.
3. Build, then run `test/lab.sh check mitmproxy`. The addon uses mitmproxy's internals (`set_default_headers`, the rule
   parsers), so the lab check is required for every version.

## Implementation record

### 2026-12-24: packages added (mitmproxy 12.3.2-r1, luci-app-mitmproxy 1.0.0-r1)

- Both packages built in the 25.12.5 and 25.12.6 x86/64 SDKs. mitmproxy: 14 MB apk, 47 MB installed, about 63 MB after the
  first start; its build takes about a minute, most of it Rust. A complete local `build.sh` run built mitmproxy and the
  packages before stuntman and was then stopped by hand, because the other packages did not change.
- `test/lab.sh check mitmproxy` on fresh 25.12.5 guests, alone and with `luci-app-fullcone` from the feed enabled: all 12
  checks passed. They cover IPv4 and IPv6 capture by MAC address, the QUIC reject, the token, HTTPS and the closed WAN port of
  mitmweb, the automatic bypass, the domain scope, every rule type and a broken rule, the record limit, a stopped and a
  killed process, the time limit with a HAR file, and WireGuard from another network namespace, also after a firewall reload.
- LuCI pages in Chromium against the lab, over HTTP and HTTPS: settings, start, mitmweb in the frame with live records, clear,
  a rule made in the form and applied, the QR code, the certificate download, stop, download and deletion of a saved
  capture, shutdown.
- `apk del` during a running capture ended it and left only `/etc/config/mitmproxy` and `/etc/mitmproxy`.
- Measured in the lab guest: capture ready 1.9 s after the first start and 0.6 s after later ones, 82 to 86 MB resident.
- Found by the lab and fixed:
  - `devices` is a keyword of nft and cannot name a set.
  - uhttpd's own certificate is in DER, which Python's `ssl` does not load.
  - The status file of the previous run made a starting process look ready, so the first seconds were not captured. rpcd now
    compares the PID.
- The lab once came up without its static route to 203.0.113.0/24, although netifd listed it; `ifup wan` restored it. The
  packages were installed by then, but no capture had been started.
- Not checked: a real phone with its apps, the packages on a production router with OpenClash, throughput on router hardware,
  and WireGuard over a real mobile network.

### 2026-12-24: check against a production firewall

- Rationale: the user asked whether the packages conflict with the firewall of the router they are for. Its live ruleset (fw4
  with OpenClash in redir-host TUN mode, Tailscale, Docker, Kubernetes with Calico, fullcone, flow offloading) was read, nothing
  was changed on it.
- Conflict found and fixed: fw4's SYN limit. In the lab, 150 captured connections at once held up 85 of 151 connections, one to
  LuCI among them. Such connections are now accepted before the limit (see Decisions); the same test then passed.
- No conflict in: the ports 18080 to 18082 and 51830 (free), the priorities (`dstnat - 5` comes before the redirects of fw4,
  OpenClash, Docker and kube-proxy), OpenClash's packet marks (the `local` routing table comes first). `nft -c` accepted the
  addon's rules on the router.
- Impact: `mitmproxy_wg` became `mitmproxy_udp`, and `mitmproxy_tcp` is new. The user guide has a section on other firewall
  software.
- Verified: `test/lab.sh check mitmproxy` has two new checks, the SYN limit and a table that marks and redirects the same traffic
  as OpenClash does. All 14 passed on a fresh 25.12.5 guest with flow offloading on. The proxy port stayed closed on the WAN
  during a capture.
- Not checked: a capture on the production router itself, with the real OpenClash.

### 2026-12-24: mitm.it is never bypassed (luci-app-mitmproxy 1.0.0-r2)

- Rationale: on the first capture of an Android tablet, Chrome showed the real mitm.it, which says that the traffic does not
  go through mitmproxy, although the router redirected all web connections of the tablet.
- Cause: Chrome opens `http://mitm.it` over HTTPS first. The certificate is not installed yet, so two handshakes fail, and the
  automatic bypass then connects the device to the real site.
- Decision: the bypass skips `mitm.it`. Chrome then warns that the site does not support a secure connection, and "Continue to
  site" opens mitmproxy's certificate page. The guide and the Certificate page mention the warning.
- Impact: none for other hosts.
- Verified: in the lab, Chromium 161 ended on the real site with r1, and on the certificate page after "Continue to site" with
  the fix. The lab check tries `https://mitm.it` three times with a client that rejects the certificate.
- Not checked: Chrome on the tablet itself.

### 2026-12-24: the end of a bypass closes its connections (luci-app-mitmproxy 1.0.0-r3)

- Rationale: with the certificate installed on the Android tablet, HTTPS was recorded, but not `www.google.com`: it was on the
  bypass list. Clear would have emptied the list, but Chrome keeps its connections open and would have gone on using a direct one.
- Decision: Clear, and a start after a stop, also close the open connections that pass through because of the bypass. Decrypted
  connections, and those outside the domain scope, stay open. The addon finds them by client address and host name in mitmproxy's
  list of connections, so there is no second list to keep.
- Impact: an app with a pinned certificate has to reconnect after Clear. Its first two attempts fail again, then it is bypassed
  again. The guide now says that a bypass counts for the whole device, not for one app.
- Verified: a new lab check holds a direct and a decrypted connection open during Clear. It failed with r2 and passes with r3,
  as do the other checks on a fresh 25.12.5 guest with flow offloading. Stop and start was tried by hand in the lab. On the
  production router with r2, the user was told to use Shut down and Start capture, and then saw `www.google.com` in the records.
- Production check: r3 upgraded from the feed; settings, CA and firewall rules stayed the same. Clear was not tried there.
- Not checked: an iPhone; WireGuard over a mobile network.

### 2026-12-24: devices with a public IPv6 address (luci-app-mitmproxy 1.0.0-r3)

- Rationale: a Windows PC, added as a second device on the production router, got `ERR_CONNECTION_RESET` for every site it
  opened over IPv6, mitm.it among them.
- Cause: mitmproxy's option `block_global` is on by default and drops clients with a public address, against open proxies. LAN
  devices have public addresses for IPv6. The first tablet only used IPv4, and the lab's client has a private address.
- Decision: the init script turns `block_global` off. fw4 already keeps the proxy port closed: only redirected connections are
  accepted on it, and only the chosen devices are redirected.
- Impact: with the firewall turned off, nothing but the redirect rules limits who can reach the proxy port.
- Verified: a new lab check requests a page from a public IPv6 address. It failed with r2 and passes with r3. The check that
  mitmweb is closed on the WAN now covers the proxy port and IPv6 too, and expects a refused connection. All 14 checks passed on
  a fresh 25.12.5 guest with flow offloading.
- Production check: with r3 the PC opens `https://mitm.it` (reported by the user), and the log shows a TLS client with a public
  IPv6 address. That one connection ended with an `OpenSSL.SSL.Error` inside mitmproxy; the process ran on until it was shut down.
