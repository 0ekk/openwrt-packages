# NATMap (natmapt, luci-app-natmapt, natmapt-telegram-bot)

Public TCP/UDP ports for LAN hosts behind a full cone NAT, with
[natmap](https://github.com/heiher/natmap). A fork of
[openwrt-natmapt](https://github.com/muink/openwrt-natmapt) (20a3b03, MIT) and
[luci-app-natmapt](https://github.com/muink/luci-app-natmapt) (1b023f9, Apache-2.0) that starts
reliably at boot and adds a Telegram bot. Config format and package names are upstream's.
Design notes: [plans/2026-11-30-natmapt.md](plans/2026-11-30-natmapt.md).

## Install

With the feed configured (see the README):

```sh
apk add luci-app-natmapt natmapt        # LuCI: Network -> NATMap
apk add natmapt-telegram-bot            # optional
```

Notification and client scripts outside the main package:
`natmapt-notify-script-{telegram,pushbullet,pushover}`, `natmapt-client-script-{transmission,deluge}`.
The bot sends its own notifications and does not need `natmapt-notify-script-telegram`.

## Coming from upstream packages

1. `cp /etc/config/natmap /root/natmap.upstream`
2. `apk add natmapt luci-app-natmapt`. Naming the packages without a tag moves them from a tagged
   repository (`natmapt@<tag>` in `/etc/apk/world`) to this feed. The config stays; items without
   a name get one (`item1`, `item2`, ...), because the ID of an unnamed section changes when an item
   before it is deleted.
3. Remove own workarounds that start natmap at boot or on interface events (e.g. a script in
   `/etc/hotplug.d/iface/` and its line in `/etc/sysupgrade.conf`).

Back: `apk add natmapt@<tag> luci-app-natmapt@<tag>`, then, for the old section IDs,
`cp /root/natmap.upstream /etc/config/natmap && /etc/init.d/natmap restart`. The renamed items
also work with upstream, so the copy is optional.

## Service

| Command | Effect |
|---|---|
| `/etc/init.d/natmap reload [item]` | Applies the config; only items whose natmap options changed restart |
| `/etc/init.d/natmap restart [item]` | Drops the mappings and gets new ones (new public ports) |
| `/etc/init.d/natmap stop [item]` | Stops until the next reload (an interface event also reloads) |

An item without an address on its interface is skipped (`logread -e natmap`: "waiting for an
interface event") and starts when the interface comes up. An item that is only forwarded to another
LAN host keeps its mapping. Notifications, DDNS updates and client updates that fail are retried
after 15 s, 1, 5 and 10 min, unless a newer mapping has replaced them by then.

Tokens (`notify_tokens`, `ddns_tokens`) are `NAME=value` per entry. The value is taken literally:
no quotes are needed and nothing in it is executed. `PATH`, `IFS`, `ENV`, `LD_*`, `BASH*`, `PS0`
to `PS9` and `CURL*` are refused.

Event for other programs: `ubus listen natmap.update` (the JSON of `/var/run/natmap/<pid>.json`).

## Telegram bot

1. Create a bot with [@BotFather](https://t.me/BotFather) (`/newbot`) and turn off groups for it
   (`/setjoingroups`).
2. LuCI → Network → NATMap → Telegram Bot: enter the token, Enable, Save & Apply.
3. Send the bot any message, then `logread -e natmap-bot`: "ignoring user `<id>`, not allowed".
   Put that ID into Allowed users.
4. Put every LAN host that must never be reachable from the Internet into Denied targets, for
   example a hypervisor or a NAS management address.

| Command | Effect |
|---|---|
| `/list` | Items, targets and public addresses; tap an item for buttons |
| `/add tcp\|udp PORT IP[:PORT] [name]` | New item with DNAT to a LAN host |
| `/set ITEM [proto=] [port=] [to=IP[:PORT]] [name=...]` | Change an item; `name=` takes the rest of the line |
| `/on ITEM`, `/off ITEM`, `/restart ITEM`, `/del ITEM` | Switch, get a new public port, delete |

New public addresses arrive as messages (`option notify '0'` turns that off).

Security:

- Only private chats of the listed user IDs get an answer. Every change needs a tap on Confirm by the
  same user within 2 minutes and goes to the system log.
- Targets are limited to the IPv4 subnets of `list network` (default `lan`), never an address of the
  router or a `list deny` address. The bot writes only plain options of an item; scripts, tokens
  and custom commands, which run as root, can only be set in LuCI or a shell.
- It checks only what it writes: turning on an item that an administrator made is allowed, whatever
  its target is.
- Whoever has the token can read and answer the bot's messages, but cannot pose as an allowed
  user. Whoever has the Telegram account of an allowed user can open ports: use two-step
  verification there.
- If `uci changes natmap` is not empty the bot refuses to save, so it never commits half-finished
  edits. Edits open in LuCI are not affected; LuCI shows them as before.

`option api_url` takes a self-hosted Bot API server. The connection is verified against
`ca-bundle`. A router that can only reach Telegram through a proxy needs a transparent one: `uclient` cannot
tunnel TLS through an HTTP proxy (no CONNECT), so the bot has no proxy option.

## Build and test

```sh
./build.sh
test/lab.sh up && test/lab.sh check natmapt   # root + KVM, jq, python3
```

The tests run a STUN server, HTTP keep-alive server, notification, DDNS and Telegram API mocks
(`test/natmapt/mock.py`) behind the lab's PPPoE server.
