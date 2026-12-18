# pppoe-watchdog: re-dial, then reboot, when the WAN gets no IPv4 address

## Rationale

On 2026-12-15 the PPPoE session of the router this feed is built for dropped twice. pppd re-dials by itself
(`persist`), so a watchdog only helps when that does not bring the address back: a stuck pppd or netifd, or a
network card that needs a reset. The causes of both drops are not known yet. The user asked for an automatic
restart when the router has had no IP address for more than 3 minutes, and chose to re-dial first and reboot second.

## Decisions

| Topic | Decision | Why |
|---|---|---|
| Trigger | No IPv4 address on the netifd interface (`ifstatus`), checked every 10 s | That is what was asked for. A ping check would also fire when its target or a proxy fails |
| Actions | Re-dial (`ifup`) after `timeout` (180 s) without an address, reboot after another `timeout` | User's choice: the cheap step first |
| Reboot limit | `max_reboots` (3) in a row. The count is kept in `/etc/pppoe-watchdog.reboots` across the reboots and removed once there is an address; after the limit it re-dials every `timeout` | A long ISP outage must not become a reboot every 6 minutes for hours. Each reboot stops everything else on the router too, for example a Kubernetes control plane |
| Wanted downtime | No action while the interface's `autostart` is false (`ifdown`) or netifd does not answer | `ifdown wan` is a decision, not a fault, and an unknown state must not lead to a reboot |
| Time base | `/proc/uptime` | NTP steps the clock after a boot |
| Settings | uci `interface`, `timeout` (at least 30 s), `max_reboots` (0: never reboot); values that are not numbers fall back to 180 and 3 | A typo must not cause a reboot loop; the lab test needs short values |
| Service | procd instance with respawn and a reload trigger on its config; the default postinst enables and starts it | As for the other services of the feed |
| Rejected | cron (one-minute steps, a test with short timeouts is not possible); procd's watchdog (reacts to a hung system, not to a missing address) | |

## Impact

- A reboot by the watchdog takes everything on the router down for about a minute, including a Kubernetes control
  plane that runs there.
- `/etc/pppoe-watchdog.reboots` is written only right before a reboot, at most `max_reboots` times in a row.
- The system log of a boot that ends with a watchdog reboot is lost (logd keeps it in memory). The line logged when
  the address comes back says how many reboots there were.
- New dependency: `jsonfilter`, part of the default images.

## Verification

QEMU lab (OpenWrt 25.12.5 behind PPPoE), 2026-12-15:
- `test/pppoe-watchdog/check.sh` with `timeout` 30 s and `max_reboots` 1: 5/5 pass in 291 s. No action while
  the address is there. With the ISP gone (WAN tap down): a re-dial after 30 s and a reboot 30 s later, the count 1
  kept across the reboot; afterwards re-dials only and no second reboot. ISP back: address, count removed, recovery
  line logged. `ifdown wan`: no action for 45 s.
- The same logic with fixed values and 2 reboots: two reboots, then 4 minutes of re-dials only, then recovery.
- Install over a hand-installed copy whose files were removed first: running with `wan 180 3`. Reinstall keeps a
  changed config. `timeout abc` and `max_reboots x`: the process keeps running. A uci change restarts the instance
  with the new values. `apk del` stops it and removes the files and the rc.d link.
- Not tested: a real ISP outage on a router, and a reboot of a Proxmox VM (the lab runs plain QEMU).

## Implementation record

### 2026-12-19: no reboot while another default route is up (release 2)

Rationale: the router gets an LTE backup WAN (a Quectel EC20 as QMI interface `wwan`, default route with metric 50).
When PPPoE fails, the router stays online over LTE. A watchdog reboot would cut that path too, together with the
remote access and the Kubernetes control plane the backup is there for.

| Topic | Decision | Why |
|---|---|---|
| Backup detection | Any IPv4 default route of the main table on a device: `/proc/net/route`, destination `00000000`, interface not `*` (unreachable and prohibit routes) | The watched interface has no address at that point, so such a route belongs to another uplink. No new setting, and it does not depend on `ip` (busybox or ip-full) |
| Behavior | Re-dial every `timeout` instead of rebooting; the reboot count file is left alone | The same as after `max_reboots`; reboots come back once the backup route is gone |
| Rejected | A uci list of backup interfaces checked through `ubus` | A setting for what the routing table already shows |

Impact:
- On a router with any other default route in the main table (for example a DHCP management network, as in the
  lab), the watchdog only re-dials and never reboots.
- Package release 2; no new dependency.

Verification:
- QEMU lab (OpenWrt 25.12.5), 2026-12-19: the first run of `test/pppoe-watchdog/check.sh` failed at "ISP gone":
  the lab's DHCP management interface has a default route, which now counts as a backup. The suite turns that route
  off while it runs (`network.mgmt.defaultroute=0`) and restores it at the end. Second run: 6/6 pass, among them the
  new case: with a default route on br-lan and the ISP gone, re-dials every 30 s and no reboot; without it, the next
  step is the reboot.
- Router, 2026-12-19: the new script copied over `/usr/sbin/pppoe-watchdog` and the service restarted; the main
  table has default routes on `pppoe-wan` and `wwan0`. Not tested yet: a real PPPoE outage with LTE up.
