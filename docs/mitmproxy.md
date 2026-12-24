# mitmproxy: capture the HTTPS traffic of chosen devices

`luci-app-mitmproxy` sends the web traffic of the devices you choose through [mitmproxy](https://mitmproxy.org/) on
the router and shows mitmproxy's own web interface, mitmweb, under Services → mitmproxy. Only capture devices that are
yours, or whose users agreed: the records contain passwords and session cookies.

x86/64 only. The packages need about 65 MB of storage, plus OpenWrt's Python 3.13. A capture needs
about 90 MB of memory and up to 100 MB more for the records (setting).

## Capture a device

```sh
apk add luci-app-mitmproxy
```

1. Settings: choose the device, then Save & Apply.
2. Capture: press Start capture.
3. On the device, open <http://mitm.it> and install the certificate. If Chrome warns that the site does not support a secure
   connection, choose "Continue to site". On an iPhone or iPad also turn the certificate on under Settings → General →
   About → Certificate Trust Settings.
4. Press Clear, then use the app. Restart it if nothing appears: connections from before the start are not captured.

A capture stops after 60 minutes (setting) and never starts at boot. After Stop capture the records stay readable; Shut
down ends mitmproxy and frees its memory.

## What you will not see

- **Apps that pin their certificate**, and most Android apps, which ignore certificates that the user installed. After two
  rejected connections to a host the device gets a direct connection to it, so that the app keeps working. The Capture
  page lists these hosts. This counts for the whole device: when one app rejects the certificate for a host, the browser's
  traffic to it is not recorded either. Clear tries all hosts again. To record such a host anyway, turn off *Bypass hosts
  that reject the certificate* in the settings; the other app then cannot reach it during the capture.
- **Other ports.** TCP ports 80 and 443 are captured (setting). UDP port 443 is rejected, so apps use TCP instead of QUIC.
- **Bodies over 5 MB.** They pass through and only their headers are recorded.
- **Traffic to the router itself**, such as LuCI and DNS.

## With other firewall software

- **Zones.** The device must be in a firewall zone that accepts input, as `lan` does. In a guest zone that rejects input,
  its web connections fail during a capture. To use the Capture page over a VPN zone that rejects input, such as
  Tailscale, allow TCP port 18082 there (18081 when LuCI is opened over HTTP).
- **OpenClash.** Captured connections leave as the router's own, so OpenClash handles them only with its proxy for the
  router itself turned on (`router_self_proxy`), and its rules for single LAN devices do not apply to them.
- **Full cone NAT.** With WireGuard capture enabled, add port 51830 to `exclude_port` of `luci-app-fullcone`, so that no
  LAN device gets this port on the WAN.

## Decrypt only some domains

Settings → Decryption: with entries in *Only these domains*, everything else passes through unread. *Never these domains*
is the opposite. Both include subdomains.

## Change the traffic

The Rules page blocks requests, changes headers and bodies, sends requests to another URL, or answers them with a file on
the router. Filters use [mitmproxy's syntax](https://docs.mitmproxy.org/stable/concepts/filters/). A rule that mitmproxy
does not understand is skipped and named on the Capture page.

## Capture a phone away from home

1. Settings → WireGuard: enable it and enter the router's public name or address. Behind carrier-grade NAT, use a name
   with an IPv6 address, or a mapped port as `host:port`.
2. Start a capture and scan the QR code on the Certificate page with the WireGuard app.
3. Turn the tunnel on and install the certificate as above.

The UDP port (51830) is open only during a capture. The tunnel is for one device at a time.

## Remove

```sh
apk del luci-app-mitmproxy mitmproxy
rm -r /etc/mitmproxy                # the certificate's private key and the WireGuard keys
```

Also remove the certificate from the devices.

## Command line

```sh
ubus call luci.mitmproxy start      # stop, clear, shutdown, status, files
```

`mitmproxy`, `mitmdump` and `mitmweb` also work on their own, without the LuCI app.
