# Netdata (netdata-ssl, luci-app-netdata)

Netdata 1.33.1 built with HTTPS, and its LuCI pages. The official package is built without HTTPS.
Config format and package names are those of the `@fantastic` feed, which dropped both packages;
the build follows the official `netdata` 1.33.1-r8 (source, patches, CVE-2023-22496 and CVE-2023-22497
fixes, system SQLite). Design notes: [plans/2026-11-30-fantastic-ports.md](plans/2026-11-30-fantastic-ports.md).

## Install

```sh
apk add luci-app-netdata netdata-ssl     # LuCI: Status -> Netdata
```

`netdata-ssl` and the official `netdata` use the same files, so apk refuses to install both.

## Coming from the `@fantastic` feed

1. `apk add netdata-ssl luci-app-netdata stuntman-client`: naming them without a tag moves them
   to this feed. `/etc/config/netdata` and an edited `/etc/netdata/netdata.conf` stay as they are.
2. When nothing else uses the tag (`grep @fantastic /etc/apk/world`): remove the feed lines from
   `/etc/apk/repositories.d/customfeeds.list`, the key in `/etc/apk/keys/` and its line in `/etc/sysupgrade.conf`.
   Without the feed but with tagged packages in `world`, `apk upgrade` stops with an error.

## Memory

An edited `netdata.conf` keeps its settings; the new defaults are in `netdata.conf.apk-new`. To use them:

```
[global]
	memory mode = alloc
	history = 1800
[plugins]
	tc = no
[statsd]
	enabled = no
```

- `memory mode = alloc`: the charts are in the daemon's memory only. The default `save` keeps a
  second copy in `/var/cache/netdata`, which is RAM on OpenWrt. The history is lost at a restart.
- `history`: samples kept per dimension (1800 is about one hour at `update every = 2`; netdata rounds it up to 1948).
- `tc`: charts of traffic control; a bash script runs all the time. `statsd`: receives metrics of
  other programs on port 8125.

Delete the lines for upstream's behavior. The LuCI "Advanced" page edits this file and reloads the service.

## Security

- The nginx user and password of `user_passwd` has no default any more: with authentication on and no
  hash the password file is empty, so nobody can log in. The LuCI page makes a hash with `openssl passwd -apr1`.
- `allow connections from` in `netdata.conf` limits who can connect: localhost, private IPv4, IPv6 link-local
  (`fe80:*`) and ULA (`fd*`). An edited `netdata.conf` without the IPv6 patterns shows an empty LuCI page
  when the browser reaches the router's name over IPv6: add them to both `allow` lines.
- Netdata 1.33.1 is from 2022 and upstream does not maintain it. Do not expose it to the Internet.

## Build and test

```sh
./build.sh
test/lab.sh up && test/lab.sh check netdata-ssl
```
