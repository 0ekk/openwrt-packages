# openwrt-packages

A small apk feed for stock OpenWrt (25.12 and later), built with the official SDK on GitHub
Actions and published on GitHub Pages: `https://0ekk.github.io/openwrt-packages/` (a browsable
index with the install commands for every feed).

| Packages | What |
|---|---|
| `luci-app-fullcone`, `fullcone`, `kmod-ipt-fullconenat`, `iptables-mod-fullconenat` | UDP (optionally TCP and NAT66 IPv6) full cone NAT (NAT1) for firewall4: [docs/fullcone.md](docs/fullcone.md) |
| `luci-app-natmapt`, `natmapt`, `natmapt-telegram-bot`, `natmapt-*-script-*` | Public TCP/UDP ports behind a full cone NAT (NATMap), a fork that starts reliably at boot and has a Telegram bot: [docs/natmapt.md](docs/natmapt.md) |
| `luci-app-netdata`, `netdata-ssl` | Netdata 1.33.1 with HTTPS, with the CVE fixes of the official package and little memory: [docs/netdata.md](docs/netdata.md) |
| `rtp2httpd`, `luci-app-rtp2httpd` | [Stream proxy and LuCI settings](docs/iptv.md) with live reload of local playlists and guides |
| `luci-app-iptv-channels` | Scheduled M3U, Sichuan export and XMLTV import. This fork needs an independent source. [Read before upgrading](docs/iptv.md#upgrading-and-rolling-back) if you use device login. |
| `stuntman-client` | STUN client for the NAT check of `luci-app-natmapt` |
| `luci-app-sidestore-loopback` | [SideStore loopback](https://github.com/taney/luci-app-sidestore-loopback) under Services → SideStore Loopback: the router reflects an iPhone's traffic for 10.7.0.1 back to it, so SideStore and similar apps work without LocalDevVPN. Off by default. In SideStore turn off Use Local VPN; [use over Tailscale](docs/plans/2026-12-22-sidestore-loopback.md#2026-12-22--use-from-an-iphone-also-over-tailscale). Settings in `/etc/config/sidestore_loopback` |
| `pppoe-watchdog` | Re-dials the WAN after 3 minutes without an IPv4 address, then reboots the router, at most 3 times in a row and never while another default route (such as an LTE backup) is up. Settings in `/etc/config/pppoe-watchdog`, log tag `pppoe-watchdog` |
| `luci-app-lte-modem` | QMI LTE modem such as the Quectel EC20 under Network → LTE Modem: signal, SMS in and out (UCS-2, multipart), airplane mode, AT commands, and a Telegram bot for SMS, WAN changes and the public IP. With `vowifi` installed also its switch, state and SMS. Settings in `/etc/config/lte-modem`, log lines start with `lte-modem:` |
| `vowifi` | Wi-Fi calling tunnel (IKEv2 to the carrier's ePDG, EAP-AKA by the SIM in the LTE modem of `luci-app-lte-modem`): strongSwan under `/usr/lib/vowifi`, only the tunnel's own addresses routed into `vowifi0`; IMS registration and SMS over IP in `vowifid`. Not yet tried with a carrier: [docs/plans/2026-12-19-vowifi.md](docs/plans/2026-12-19-vowifi.md). Settings in `/etc/config/vowifi` |
| `luci-app-mitmproxy`, `mitmproxy` | HTTPS capture of chosen devices with [mitmproxy](https://mitmproxy.org/) 12, with its web interface under Services → mitmproxy: time limit, domain scope, rules, saved captures, and a remote phone over WireGuard: [docs/mitmproxy.md](docs/mitmproxy.md) |
| `kubelet`, `kubeadm`, `kubectl`, `crictl` | Kubernetes node tools, static, new patch releases are packaged automatically. [Read before installing](docs/kubernetes.md): pin the minor version |
| `luci-app-openclash` | [OpenClash](https://github.com/vernesong/OpenClash) release file, published unchanged |

Builds exist for each file in [sdk/](sdk/) (now: 25.12.5 and 25.12.6, x86/64). Kernel modules
only install on the exact kernel of that release.

## Use the feed on a router

```sh
wget -O /etc/apk/keys/openwrt-packages.pem https://0ekk.github.io/openwrt-packages/keys/openwrt-packages.pem
echo /etc/apk/keys/openwrt-packages.pem >> /etc/sysupgrade.conf
echo https://0ekk.github.io/openwrt-packages/25.12.5/packages/x86_64/packages/packages.adb >> /etc/apk/repositories.d/customfeeds.list
echo https://0ekk.github.io/openwrt-packages/25.12.5/packages/x86_64/luci/packages.adb >> /etc/apk/repositories.d/customfeeds.list
echo https://0ekk.github.io/openwrt-packages/25.12.5/targets/x86/64/packages.adb >> /etc/apk/repositories.d/customfeeds.list
apk update
apk add luci-app-fullcone
```

Like the official download server, packages are split by architecture into `packages/<arch>/packages/`
and `packages/<arch>/luci/` (LuCI apps), and kernel modules by target into `targets/<target>/` (they
only install on that target's kernel); a router needs all three lines. Earlier feed paths
(`<release>/<target>/` and `<release>/packages/<arch>/packages.adb`) are gone: replace those
lines with the three above.

Upgrade: `apk update && apk upgrade` (everything), or only these packages with
`apk add -u luci-app-fullcone fullcone iptables-mod-fullconenat kmod-ipt-fullconenat`, which
also upgrades their dependencies (e.g. `luci-base`); add `--simulate` first. Kubernetes has its own
order: [docs/kubernetes.md](docs/kubernetes.md). Packages that were
installed from files stay pinned to that file until `apk add <name>` re-adds them by name.

Compare the downloaded key with [keys/openwrt-packages.pem](keys/openwrt-packages.pem) in this
repository. Firmware upgrades (attended sysupgrade cannot include feed packages):
[docs/firmware-upgrade.md](docs/firmware-upgrade.md).

## Add a package

1. Put an OpenWrt package directory in `package/<name>/`. `package/` is built as a feed, so
   dependencies from the OpenWrt base and packages feeds are pulled in automatically.
2. Optional QEMU test: `test/<name>/check.sh`, sourced by `test/lab.sh check`.
3. Bump `PKG_RELEASE` (or the version) on every change, otherwise `apk upgrade` ignores it.
4. Push to `main`: the `feed` workflow builds, signs and publishes.

A noarch package whose upstream release file should be published unchanged needs no build:
add `<sha256> <url>` to [prebuilt.list](prebuilt.list); to update it, replace the line.

## Add a release or target

`sdk/new.sh <release> <target>` (e.g. `sdk/new.sh 25.12.6 x86/64`) writes
`sdk/<release>-<target>.env` from the release's download directory: SDK name and sha256 from
`sha256sums`, kernel pin from the `kmods/` directory name. Commit it and push. Keep the old file
until no router uses it.

## Build and test locally

```sh
./build.sh [sdk/<release>-<target>.env]   # out/*.apk; MIRROR=https://<mirror>/openwrt to change the host
test/lab.sh up && test/lab.sh check       # root + KVM; needs qemu-system-x86_64 and pppoe-server
test/lab.sh down
ROUTER=root@<router> ./install.sh         # install out/*.apk without the feed
```

## Signing

The workflow signs `packages.adb` with the `APK_SIGN_KEY` secret (EC P-256 private key, PEM);
the public half is `keys/openwrt-packages.pem`. To rotate: make a new pair, replace the secret
and `keys/`, and install the new public key on every router. Design notes: [docs/plans/](docs/plans/).
