# Port netdata-ssl, luci-app-netdata and stuntman-client from the @fantastic feed

## Rationale

After the natmap fork, the router only needed the third-party `@fantastic` feed for three packages.
That feed dropped `netdata-ssl` and `luci-app-netdata` in January 2026 as no longer maintained; its source
(muink/openwrt-netdata-ssl) is from 2023 and has none of the two CVE fixes that the official package got on
2026-11-18. A published copy of the old build is still there, and the feed is a second signing key
that can install code as root. The official `netdata` is built with `--disable-https`, and the
router serves Netdata with a certificate. The user also asked for lower memory use.

## Decisions

| Topic | Decision | Why |
|---|---|---|
| `netdata-ssl` | The official Makefile and patches (openwrt/packages df68d81, 1.33.1-r8, including CVE-2023-22496, CVE-2023-22497 and system SQLite), without `--disable-https`, with `libopenssl`; name, UCI config, init script and nginx location of muink/openwrt-netdata-ssl (1051ec8) | Same version and patches as the official package, the same package name for an in-place upgrade (r9 > r4 and > r8) |
| Dashboard patch | `005-freebsd.patch` (35 MB, the dashboard rebuilt from BSD-licensed parts) is applied from the packages feed at the SDK commit, not copied; the same file in both SDKs | It would make the repository 12 times larger |
| Upgrading to 2.x | Not done | Official 25.12 stays at 1.33.1 too; newer versions are much larger |
| Install conflict | `EXTRA_DEPENDS:=!netdata (>=0)` | `CONFLICTS` only works for opkg. apk overwrites nothing but leaves a half-installed package when it hits a file of the other |
| Memory defaults | `netdata.conf`: `memory mode = alloc`, `history = 1800`, `tc = no`, `[statsd] enabled = no`; everything stays in the package and can be turned on again in the file | `save` keeps every chart a second time in `/var/cache/netdata` (RAM on OpenWrt); the rest ran without use on the router |
| SQLite log | One-line patch `030-small-SQLite-WAL.patch`: checkpoint every 64 pages, truncate to 256 KB | The log reached 4 MB in RAM for a 0.2 MB database; 1.33.1 has no setting for it |
| Not used | One web thread: no measurable effect. `ram` instead of `alloc`: 1.4 MB more | Measured in the lab |
| Stop and restart | `stop_service` with `pgrep -f /usr/sbin/netdata \| xargs kill -9` removed; procd stops the daemon. The daemon's file is in `procd_set_param file` | The kill hit every process with that path on its command line, such as an SSH session; an upgrade left the old daemon running |
| nginx password | No default `user_passwd` hash and no shipped `netdata.htpasswd` | Upstream's hash is public, so its default user and password were known; an empty file denies everyone |
| `luci-app-netdata` | Pages of muink/luci-app-netdata (a9e59b2), version 26.334, no translations | Same as `luci-app-natmapt` |
| `stuntman-client` | Client only, stunserver 1582042 as upstream, `1.2.17~1582042c-r20261130`, built with `-Os` and `gc-sections`; `files/boost` has stand-ins (30 lines) for the parts of boost that it uses (shared_ptr, scoped_ptr, scoped_array, CRC-32, assert) | Upstream needs `boost/host`: a 130 MB download and a compiler build for four headers. Binary 53 KB instead of 90 KB. The version must sort above `1.2.17~1582042c-r20260906` |
| Build dependencies | `build.sh` also uses the packages feed, at the commit in the SDK's `feeds.conf.default`, for `libuv` and `libsqlite3` | Same method as the base feed |

## Impact

- New packages in the feed: `netdata-ssl`, `luci-app-netdata`, `stuntman-client`. Dependencies from the official feed:
  `libuv1`, `libjson-c5`, `libuuid1`, `libsqlite3-0`, `libopenssl3`, `zlib`.
- Upstream code: netdata 1.33.1 (sha256 in the Makefile), stunserver at a commit (sha256 of the GitHub tarball).
- An edited `netdata.conf` keeps its settings; the memory settings have to be added by hand (docs/netdata.md).
- With `alloc` a restart loses the history; with `save` the old `stop` (`kill -9`) also lost it.
- Known limits: netdata 1.33.1 is no longer maintained upstream; only the CVE fixes of OpenWrt are applied.
- Trust: these packages are signed with the key of this feed, so the `@fantastic` key can go.

## Verification (2026-11-30, 2026-12-01, QEMU lab, 25.12.5)

- `./build.sh` completes for `sdk/25.12.6-x86-64.env` and `sdk/25.12.5-x86-64.env`; only the 25.12.5 packages
  ran in the lab.
- Fresh VM, `test/lab.sh check`: 53 of 53 (fullcone 19, natmapt 24, netdata-ssl 7, stuntman 3). netdata-ssl:
  disabled by default and no default password; HTTPS with a verified certificate from the LAN; `alloc` and
  about one hour of history, a small SQLite log, no tc script; `start` restarts after a change of the daemon
  or the config and only then; `apk add netdata` refused; nginx authentication without a hash denies
  everyone. stuntman: the boost stand-ins (CRC-32 check value), binding and behavior test, the NAT check of
  `luci-app-natmapt`.
- Upgrade from the `@fantastic` packages (edited `netdata.conf`, own certificate, HTTPS): `apk add netdata-ssl
  luci-app-netdata stuntman-client` upgraded the three, the two config files stayed byte for byte, HTTPS
  answered; after removing the feed lines and the key `apk upgrade --simulate` has no error.
  Before the final init script the upgraded daemon was still the old process; the new one restarts it.
- Memory (VM with 1 GB, charts of a small machine, RssAnon of the daemon + `/var/cache/netdata`):
  upstream defaults 11.6 + 13.1 MB; `ram` 11.6 + 4.3; `ram` and one hour 7.9 + 4.3; `alloc`, one hour and no
  tc/statsd 5.8 + 4.3; final package with the SQLite patch 6.3 + 0.5 MB. With the old defaults a router
  with 245 charts and 655 dimensions had 16.2 + 16.8 MB plus a 2.4 MB bash for `tc`.
- `stuntman-client`: binary 53 KB instead of 90 KB, peak of a run 3.8 MB (mostly the shared `libcrypto`), the same as before.
- Test faults fixed on the way: `pidof netdata` also finds the init script; `pgrep -f` patterns matched
  the test's own shell; the history is rounded to 1948.
- Live, 2026-12-01, 25.12.5 router, from the published feed: `apk add` moved the three packages off the
  tagged feed without another change, both netdata config files stayed byte for byte; after adding the memory
  settings to the edited `netdata.conf` and a restart the new daemon answers over HTTPS with `alloc`, history
  1948 and no tc script; the NAT test of `stunclient` succeeds against two servers; natmap kept its process
  and public port. The feed lines, its key and the `sysupgrade.conf` line are removed; `apk update` and
  `apk upgrade --simulate` have no error.
- Live memory (before -> 70 minutes after the start, the one hour history full): daemon RSS 23.8 -> 18.6 MB
  (RssAnon 16.2 -> 10.4; 8.2 after 2 minutes), spawn server 3.2 -> 3.9 MB (RssAnon 0.6 -> 0.7),
  `/var/cache/netdata` 16.8 -> 0.6 MB, the 2.4 MB bash for `tc` gone; together 46.2 -> 23.1 MB, half. The lab
  figures above are of a short run and a smaller machine; "about a quarter" in the commit message is theirs
  and too low for the router.
- Publishing: the first deploy attempt failed (`deploy-pages` did not find the artifact uploaded one second
  earlier); running the failed job again succeeded without a change.
- IPv6 (r10): the live LuCI page stayed empty over the router's name because `allow connections from` had
  no IPv6 link-local or ULA patterns (the log: "Permission denied for client 'fe80::...'"), so the iframe to port 19999 was
  refused. The default list has `fe80:*` and `fd*` now; the source shows that a colon in the list turns off the
  DNS name matching, so the list is not wider than before for IPv4. The router's own list was edited likewise;
  the page's API answers over link-local with 200 there.
- r10 in the lab (2026-12-01, fresh VM, 25.12.5): `test/lab.sh check` 54 of 54, the new one is HTTPS over IPv6
  link-local and ULA from the LAN.
- Reboot of the live router, 2026-12-01: netdata and natmap came up by themselves; the natmap item had a new
  public port and its firewall rules within 4 minutes of uptime.
- Not tested: nginx with the package, the packages on 25.12.6.
