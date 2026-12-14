# IPTV on OpenWrt

Use `rtp2httpd` alone for an existing playlist. Add `luci-app-iptv-channels` to import trusted feeds, publish validated local files and update the guide on its own schedule. The updater has no HTTP server, resident Python service or provider login. It cannot refresh a device-bound subscription on its own. **Read [Upgrading and rolling back](#upgrading-and-rolling-back) before replacing an existing installation.**

## Install and try a feed

1. Build the matching SDK from the [repository README](../README.md). Once these packages are available from a configured feed, install with `apk add luci-app-rtp2httpd luci-app-iptv-channels`. The first app installs `rtp2httpd`. Both the proxy and automatic imports are off initially.
2. In **Services → IPTV Channels**, choose the channel format. Supply an authorized HTTP(S) source or a file under `/etc/iptv-channels/input/`. For a local test, save the example below as `channels.m3u` there. Add a separate XMLTV source if available. Use **Save & Apply**, then **Update saved sources**. Check the counts and last successful update before enabling the schedule.
3. In **Services → rtp2httpd**, select your IPTV device as the upstream interface. Configure a LAN-only listen address and port, not a bare port on all interfaces. Under **Player & M3U**, choose **Local IPTV Channels playlist** and check the interval in seconds. Enable the proxy and apply once.
4. Open `http://<router-lan-address>:5140/playlist.m3u` in a LAN player, adjusting the port. With a guide configured, the playlist points to `/epg.xml` on the same proxy. Use the proxy's `/player` and `/status` pages for diagnostics if enabled. No separate file server or cron-triggered proxy restart is needed.

```m3u
#EXTM3U
#EXTINF:-1 tvg-id="1" group-title="Examples",Example
rtp://239.1.2.3:5000
```

This synthetic multicast example tests import only. Reception requires a working provider connection, routing and multicast support. Keep the provider link separate from the LAN. Do not forward the proxy port to the internet. Restrict access to trusted clients because media links can contain private query parameters. Use HTTPS with a trusted CA for remote imports where available. Grant the app's UCI permissions only to administrators trusted with source URLs. Masking a form field leaves the value readable in UCI.

## Inputs and outputs

- **Extended M3U** uses UTF-8 and begins with `#EXTM3U`. Each `#EXTINF` row needs a name and one or more absolute RTP, UDP, RTSP, HTTP or HTTPS URLs. The importer preserves EXTINF metadata including `tvg-id` and `catchup-source`. It drops other player directives and replaces the source header. Supply the guide separately. Proxy support depends on the media protocol.
- **Sichuan channel exports** need the quoted fields listed in `FIELDS` in [the importer](../package/luci-app-iptv-channels/files/usr/share/iptv-channels/iptv_channels.py). It reads IPv4 `igmp://` addresses, groups channels, filters picture-in-picture and single-audio variants, and carries FCC, FEC and time-shift parameters into the generated URLs. Set the proxy origin to a LAN-reachable HTTP origin for direct TXT clients. The default loopback origin is for local processing by rtp2httpd. The importer does not create provider sessions, capture traffic, recover credentials, change routes or upload files.
- **Programme guides** accept plain XMLTV with a `tv` root and at least one `programme` with a `channel` and `start`. Compressed input and custom XML entities are unsupported. For a Sichuan export, a source containing literal `{id}` selects a separate `parent.jsonBackLookStr` schedule for each channel ID. Today and tomorrow are written in `+0800` with the same IDs as the M3U. Empty programme groups are allowed. A failed request, malformed schedule or entirely empty guide fails the update. An independent per-channel guide job also reads the channel export.
- **Size and time limits** are 4 MiB per channel list or individual schedule, 32 MiB for XMLTV and 15 seconds per blocking HTTP operation. Leave space for the staged file on tmpfs and a changed copy next to the destination. The importer checks syntax only. A smaller but well-formed feed can replace a larger one. Test reception and playback entitlement separately.

The importer requires a real directory at `/etc/iptv-channels/output/` and rejects a symlink there. It sets the directory mode to `0700` and publishes `sctv.m3u`, `sctv.txt` and `epg.xml` with mode `0600`. On upgrade, identical regular files keep their inodes and regain private permissions when checked. Each changed file is flushed and renamed separately. A guide failure does not roll back a successful playlist update. Publish by rename because the proxy holds an open descriptor for the guide.

To withdraw the guide, clear the guide source, save and apply the settings, and update the channels. After the proxy reloads the new playlist, `/epg.xml` returns HTTP 404. The previous guide file remains on disk.

Catch-up requires a valid source template and a player that supplies the requested programme times. The importer appends `playseek` with `&` when a query already exists. A seek parameter is not evidence of a provider's replay window. Verify a specific programme from the guide with an authorized player.

## Schedules and diagnostics

Channels default to a four-hour interval and guides to twelve hours. With scheduled updates enabled, one root cron entry checks the local clock on the hour. The intervals divide the day, starting at midnight. Changing either leaves the proxy poll interval unchanged. The importer skips triggers while an update is running. A manual update uses saved settings and ignores the schedule.

```sh
/etc/init.d/iptv-channels refresh                 # asynchronous, like LuCI
python3 -IB /usr/share/iptv-channels/iptv_channels.py channels
python3 -IB /usr/share/iptv-channels/iptv_channels.py guide
cat /var/run/iptv-channels/status.json
crontab -l | grep iptv-channels
```

The foreground command exits 0 for success, 1 on failure and 2 when busy. A failed run preserves the previous successful count and timestamp until reboot. Check path, format, free space, certificate trust and connectivity if a source fails. After editing UCI manually, commit `iptv-channels` and run `/etc/init.d/iptv-channels reload` to reconcile the schedule.

Fresh proxy configurations check `file:///etc/iptv-channels/output/sctv.m3u` every 60 seconds. `0` disables periodic checks. Choose a longer interval for a remote playlist because each poll fetches the remote content. The separate **Use Config File** mode reads `/etc/rtp2httpd.conf` instead of these UCI options.

## Routing the provider network

Never put provider prefixes in the main routing table. They are public ranges that other hosts also use. The router would send its own traffic for those hosts, such as Tailscale hole punching, out of the IPTV port with the IPTV address. Keep the routes in a separate table that only traffic leaving through the IPTV interface consults. The proxy binds its upstream sockets to that interface, so it needs no main-table route.

```sh
uci batch <<EOF
add network route
set network.@route[-1].interface='iptv'
set network.@route[-1].target='198.51.100.0/24'
set network.@route[-1].gateway='192.0.2.1'
set network.@route[-1].table='100'
set network.iptv_rule=rule
set network.iptv_rule.out='iptv'
set network.iptv_rule.lookup='100'
set network.iptv_rule.priority='101'
commit network
EOF
/etc/init.d/network reload
ip route get 198.51.100.1             # WAN
ip route get 198.51.100.1 oif eth3    # IPTV device, table 100
```

Replace the interface, device, prefix and gateway with your own. A client that binds to the IPTV address instead of the device also needs a rule for that source address.

## Upgrading and rolling back

These APKs reuse the upstream names. This is **not** a drop-in replacement for `sciptv-channels` authentication, automatic discovery, the old file service, Git sync or bespoke deployment scripts. Do not upgrade the updater if the only available input requires those features. The proxy can instead consume an existing locally published M3U on its own. A working external producer should publish by rename and include a local `x-tvg-url` if needed.

1. Keep the previous APKs and a private backup of both UCI files, `/etc/rtp2httpd.conf`, the output directory, custom scripts and the root crontab. Check available space. Do not commit backups or export logs to public services.
2. Stop the old updater before replacing it. Review custom cron wrappers separately. Remove or disable duplicate copy/restart jobs only after validating the replacement. The package manages its own hourly entry and recognizes the original direct Python entry. Custom wrappers remain in place.
3. Check for `.apk-new` files. The fork uses a `feeds` section and does not use the old `main` credentials. Review and remove unused private settings after taking a backup. Set channel and guide sources explicitly. Verify the proxy path and interval because a preserved UCI file can keep the old values.
4. To roll back, disable scheduled imports, stop the new services, reinstall the saved packages, restore the original configuration, outputs and cron entries, then restart the original services. Do not leave both update jobs enabled.

## Development

The source pins, patch responsibilities, measurements and test commands are in [the design record](plans/2026-12-13-iptv.md). See also [LuCI integration](integration/frontend-iptv.md). The repository carries the fork's instructions here rather than depending on upstream documentation for local behavior.
