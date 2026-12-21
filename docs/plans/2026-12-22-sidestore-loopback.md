# SideStore loopback package

## Design

- Purpose: iOS sideloading apps such as SideStore reach the phone's own `remotepairingd` through 10.7.0.1. On the phone, LocalDevVPN reflects that traffic and takes the only VPN slot. [luci-app-sidestore-loopback](https://github.com/taney/luci-app-sidestore-loopback) does the reflection on the router. A stateless rule swaps the source and destination address of packets sent to 10.7.0.1 on the configured interfaces, and the router forwards them back to the sender.
- Packaging: a source fork of upstream commit `490c089` (1.0.0-r2, Apache-2.0) in `package/luci-app-sidestore-loopback`. Only the Makefile is new. It uses `package.mk` and sets `SOURCE`, so the APK origin is relative to `feeds/local/`. It declares `luci-base` and `nftables` as runtime dependencies (firewall4 already pulls in `nftables-json`, which provides `nftables`), reloads rpcd after install, and uses release 3 so that it upgrades upstream's 1.0.0-r2 release file. The view, init script, UCI defaults, menu and ACL are byte-identical to upstream.
- Rejected: publishing upstream's release APK through `prebuilt.list`. Its package scripts add the package's own files and its `/etc/rc.d` link to `/etc/sysupgrade.conf`, so a firmware upgrade would restore them without the package. The fork drops those scripts. Feed packages are reinstalled after a firmware upgrade instead ([firmware-upgrade.md](../firmware-upgrade.md)).
- Behavior: off by default. When enabled, the init script loads `table ip sidestore` with one rule in a `prerouting` filter chain at priority -350: `iifname { <interfaces> } ip daddr <target> counter ip daddr set ip saddr ip saddr set <target> notrack`. The default interface is `br-lan` and the default target is 10.7.0.1. The table is separate from `inet fw4`, so firewall reloads leave it in place. procd rebuilds it on every `config.change` event for `sidestore_loopback`, and stopping or removing the package deletes it.
- Requirements and limits:
  - The firewall zone of each listed interface must allow forwarding within the zone. The default `lan` zone does.
  - 10.7.0.1 must not be a real destination for clients on those interfaces, because the rule reflects all of their traffic to it.
  - List only trusted interfaces. Traffic arriving from WAN is reflected too, but the firewall's default WAN forward policy drops it, because the reflected packets are untracked.

## Implementation record

### 2026-12-22 — package added (1.0.0-r3)

- Built in the 25.12.5 x86/64 SDK. The APK manifest shows `noarch`, origin `feeds/local/luci-app-sidestore-loopback`, dependencies `libc`, `luci-base>=0` and `nftables>=0`, and the seven package files.
- Added `test/sidestore-loopback/check.sh`. On a fresh 25.12.5 lab guest with only this APK installed, all four checks passed:
  - after install there is no table;
  - after enabling, a LAN client's connection to 10.7.0.1:49152 reached the client's own listener with 10.7.0.1 as the peer, and the payload arrived;
  - the table and the loopback survive `fw4 reload`;
  - disabling removes both.
  `apk del` then removed the init link and the table. The configuration file stayed, as conffiles do.
- The first lab run changed the setting with `uci commit` and `reload_config`, and the table did not appear. `reload_config` only reports configurations listed in its previous checksum file, so it ignored the newly installed `sidestore_loopback`. `ubus call uci commit`, a direct `config.change` event and `/etc/init.d/sidestore-loopback reload` each created the table. The test now changes settings through rpcd's `uci` object, as LuCI does.
- Static checks: `sh -n` on the init script and the lab check; `jq` on both JSON files; the view parsed as a LuCI function body. ShellCheck is not installed on the build host and was not run.
- The feed workflow built and published the package for 25.12.5 and 25.12.6.
- Verified on a production 25.12.5 router (fw4 with other nftables tables and a proxy's rules present):
  - installed from the feed and enabled through rpcd's `uci` object, which created the table;
  - a Linux host on the LAN connected to 10.7.0.1 and reached its own listener with 10.7.0.1 as the peer, and the rule counter went up;
  - the LuCI page showed the saved settings in Chromium.
- Not checked: a real iPhone running SideStore.
