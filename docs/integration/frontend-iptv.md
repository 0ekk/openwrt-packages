# IPTV：Frontend integration documentation

The view at `admin/services/iptv-channels` uses LuCI UCI and rpcd file operations. There is no new REST endpoint. `luci-app-iptv-channels` grants UCI access to `iptv-channels`, read access to `/var/run/iptv-channels/status.json` and execution of exactly `/etc/init.d/iptv-channels refresh` for writers. Do not grant general command execution or access to output files. The UCI scope includes any preserved legacy options, so assign it only to trusted administrators.

## Saved configuration

Use the named section `feeds` of type `feeds` in `iptv-channels`. Values are strings.

| Option | Meaning |
|---|---|
| `format` | `m3u` (default) or `sc` for a Sichuan channel export |
| `channels` | Required HTTP(S) URL or absolute path under `/etc/iptv-channels/input/` |
| `guide` | Optional XMLTV URL or file. `{id}` in a Sichuan source selects per-channel schedules |
| `proxy` | HTTP(S) origin without a path for `sc` (default `http://127.0.0.1:5140`) |
| `enabled` | `1` to schedule imports (off by default) |
| `channel_hours`, `guide_hours` | Each accepts `1`, `2`, `3`, `4`, `6`, `8`, `12`, `24`. Defaults are `4` and `12` |

Apply changes through the standard LuCI form. The procd reload trigger updates cron. Source fields use password widgets, but the underlying UCI values are readable by configuration administrators. Never use them as status text or include them in errors.

## Actions and status

`fs.exec('/etc/init.d/iptv-channels', ['refresh'])` starts a background update of the saved feeds. Exit code zero acknowledges dispatch, not publication. A busy updater ignores duplicate requests. Read the status file with `fs.read` every five seconds while the view is active. A missing file or missing job means no recorded attempt since boot.

```json
{
  "channels": { "state": "ok", "time": 1800000000, "success": 1800000001, "count": 2 },
  "guide": { "state": "failed", "time": 1800000002 }
}
```

`time` is the attempt start in Unix seconds. `state` is `running`, `ok` or `failed`. Optional `count` and `success` describe the last successful publication or identical feed check, even while a newer attempt is running or has failed. Counts are EXTINF rows or XMLTV programmes. Ignore additional fields. The two keys are fixed, not a channel listing. Render values as text and format timestamps in the browser's time zone. An interrupted process can leave `running` until another attempt or reboot.

`admin/services/rtp2httpd` still uses the upstream UCI section type `rtp2httpd`. The **Player & M3U** tab suggests `file:///etc/iptv-channels/output/sctv.m3u` for `external_m3u`. `external_m3u_update_interval` is in seconds, not hours. Setting it to `0` disables periodic refresh. It does not configure the importer. Do not restart the proxy after a successful import.
