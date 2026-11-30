# natmapt assertions, sourced by `test/lab.sh check` (vm, ok, fail, SSH, D and TOP come from lab.sh).
# The lab has no NAT in front of the router: the public address of a mapping is its WAN address.
NM=$TOP/test/natmapt
CTL=http://203.0.113.1:8081
# What LuCI's apply sends. reload_config would do nothing the first time after a boot.
CHANGED='ubus call service event "{\"type\":\"config.change\",\"data\":{\"package\":\"natmap\"}}"'
ctl() {
	ip netns exec fcl-wan curl -fsS -m 10 "$CTL/ctl/$1" ${2:+-d "$2"}
}
# calls <path suffix>: number of recorded API calls, consumes the record
calls() {
	ctl calls | jq --arg p "$1" '[.[] | select(.path | endswith($p))] | length'
}
until_ok() { # <seconds> <command...>
	_n=$1
	shift
	while ! "$@" >/dev/null 2>&1; do
		_n=$((_n - 1))
		[ $_n -gt 0 ] || return 1
		sleep 1
	done
}
pid() {
	vm "ubus call service list '{\"name\":\"natmap\"}' | jsonfilter -qe '@.natmap.instances.$1.pid'"
}
public() {
	vm "jsonfilter -qi /var/run/natmap/$(pid "$1").json -e '@.ip' -e '@.port' | tr '\n' ' '"
}
mapped() {
	public "$1" | grep -q '^100\.64\.0\.[0-9]* [0-9]* $'
}
pid_changed() { # <item> <old pid>
	_p=$(pid "$1")
	[ -n "$_p" ] && [ "$_p" != "$2" ]
}
rule() {
	vm 'nft list chain inet fw4 dstnat_wan' | grep -q "dport $1 .*dnat ip to $2 "
}
# reach <item> <text>: fetch from the "internet" through the item's public address
reach() {
	_a=$(public "$1" | sed 's/ $//; s/ /:/')
	[ -n "$_a" ] && ip netns exec fcl-wan curl -fsS -m 5 "http://$_a/who" | grep -q "$2"
}
wan_up() {
	[ "$(vm 'ifstatus wan | jsonfilter -e @.up')" = true ]
}

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=mock -keyout "$D/mock.key" -out "$D/mock.crt" 2>/dev/null
pkill -f "$NM/mock.py" 2>/dev/null || true
ip netns exec fcl-wan python3 -I "$NM/mock.py" 203.0.113.1 "$D/mock.crt" "$D/mock.key" >"$D/mock.log" 2>&1 &
ip netns exec fcl-lan python3 -I -c '
import http.server, socketserver, threading
socketserver.TCPServer.allow_reuse_address = True
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        out = b"lan-%d" % self.server.server_address[1]
        self.send_response(200); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
    def log_message(self, *a): pass
for p in (9096, 9097): threading.Thread(target=socketserver.ThreadingTCPServer(("192.168.1.100", p), H).serve_forever).start()' >/dev/null 2>&1 &
until_ok 10 ctl calls || fail "mock server did not start"

# As on a real router: the default route is on the WAN. Item options come from before the migration.
vm 'uci batch <<EOT
set network.mgmt.proto=static
set network.mgmt.ipaddr=10.0.2.15
set network.mgmt.netmask=255.255.255.0
set network.wan.defaultroute=1
commit network
EOT
/etc/init.d/natmap-bot stop; /etc/init.d/natmap stop; rm -f /tmp/pwned* /var/run/natmap_bot.json
/etc/init.d/network reload; uci -q revert natmap
cat > /etc/config/natmap <<EOT
config global
	option enable 1
	option def_tcp_stun 203.0.113.1
	option def_udp_stun 203.0.113.1
	option def_http_server 203.0.113.1
	option def_tcp_interval 5
	option def_udp_interval 15
	option def_udp_stun_cycle 3
config natmap
	option enable 0
	option port 114514
config natmap
	option enable 1
	option comment "web \"quoted\""
	option port 8096
	option forward 1
	option forward_mode dnat
	option forward_target 192.168.1.100
	option forward_port 9096
config natmap second
	option enable 1
	option port 8097
	option forward 1
	option forward_mode dnat
	option forward_target 192.168.1.100
	option forward_port 9097
EOT
uci delete natmap.@natmap[0]; uci commit natmap'
vm 'sh -s' < "$TOP/package/natmapt/files/natmap.defaults"
[ "$(vm "uci -X show natmap | grep -c '=natmap'")" = 2 ] && vm 'uci get natmap.item1.port; uci get natmap.second.port' | xargs | grep -qx '8096 8097' ||
	fail "unnamed items did not get a name"
ok "migration: unnamed items get a fixed name"
until_ok 30 wan_up || fail "WAN did not come up"

vm 'ifdown wan; sleep 3; /etc/init.d/natmap start 2>/dev/null'
[ -z "$(pid item1)" ] || fail "natmap runs without a WAN"
vm 'logread -e "waiting for an interface event"' | grep -q item1 || fail "no log line about the missing WAN"
vm 'ifup wan'
until_ok 40 mapped item1 || fail "no mapping after the WAN came up"
until_ok 10 rule 8096 192.168.1.100:9096 || fail "no DNAT rule"
until_ok 10 reach item1 lan-9096 || fail "the public address does not reach the LAN host"
ok "no WAN at start: mapping and DNAT appear when the WAN comes up"

p1=$(pid item1)
vm 'ifdown wan; sleep 2; ifup wan'
until_ok 40 pid_changed item1 "$p1" || fail "natmap still on the old PPPoE session"
until_ok 40 reach item1 lan-9096 || fail "mapping unreachable after a redial"
ok "PPPoE redial: reachable again"

until_ok 20 mapped second || fail "second item has no mapping"
sleep 4
p1=$(pid item1) p2=$(pid second)
# A firewall reload flushes the marker.
vm 'nft add chain inet fw4 marker; nft add rule inet fw4 marker counter comment \"marker\"'
vm '/etc/init.d/natmap reload; ubus call network.interface.wan6 down; ubus call network.interface.wan6 up; sleep 1; /etc/init.d/natmap reload; sleep 5'
[ "$(pid item1) $(pid second)" = "$p1 $p2" ] || fail "a reload without changes restarted natmap"
ok "reload without changes: nothing restarts"
vm 'nft delete chain inet fw4 marker' 2>/dev/null || true
vm 'nft add chain inet fw4 marker; nft add rule inet fw4 marker counter comment \"marker\"; /etc/init.d/natmap reload; sleep 4; nft list chain inet fw4 marker' |
	grep -q marker || fail "a reload without changes reloaded the firewall"
ok "reload without changes: the firewall is left alone"

vm 'uci set natmap.second.forward_port=9096; uci commit natmap; '"$CHANGED"
until_ok 15 rule 8097 192.168.1.100:9096 || fail "new target not in the firewall"
[ "$(pid item1) $(pid second)" = "$p1 $p2" ] || fail "a new DNAT target restarted natmap"
vm 'uci set natmap.second.port=8098; uci commit natmap; '"$CHANGED"
until_ok 15 pid_changed second "$p2" || fail "a new port did not restart its item"
[ "$(pid item1)" = "$p1" ] || fail "changing one item restarted another"
ok "changing one item leaves the others running, a new DNAT target restarts nothing"

vm 'uci set natmap.second.forward_port=0; uci commit natmap; '"$CHANGED"
until_ok 20 mapped second || fail "no mapping with forward port 0"
set -- $(public second)
until_ok 15 rule 8098 "192.168.1.100:$2" || fail "forward port 0: the DNAT port is not the public port"
vm '/etc/init.d/natmap reload; sleep 4'
rule 8098 "192.168.1.100:$2" || fail "forward port 0: rule lost after a reload"
ok "forward port 0 follows the public port, also across a reload"

# Scripts: HTTPS APIs end at the mock.
vm 'cat > /usr/sbin/natmap-curl <<"EOT"
#!/bin/sh
exec /usr/bin/curl -k --connect-to :443:203.0.113.1:8443 "$@"
EOT
chmod +x /usr/sbin/natmap-curl'
ctl calls >/dev/null
ctl fail '{"status": 401, "count": 2}' >/dev/null
vm 'uci batch <<"EOT"
set natmap.second.comment="a|b & <c> \"d\" \\ $(touch /tmp/pwned1)"
set natmap.second.notify_enable=1
set natmap.second.notify_script=/etc/natmap/notify/Telegram
add_list natmap.second.notify_tokens="TOKEN=1:x"
add_list natmap.second.notify_tokens="EXTRA=$(touch /tmp/pwned2)`touch /tmp/pwned3`;touch /tmp/pwned4"
add_list natmap.second.notify_tokens="touch /tmp/pwned6"
add_list natmap.second.notify_tokens="CHAT_ID=7 \"; touch /tmp/pwned5"
add_list natmap.second.notify_tokens="PATH=/tmp"
set natmap.second.notify_text="<comment>: <ip>:<port>"
EOT
uci commit natmap; '"$CHANGED"
sleep 5
[ "$(calls /sendMessage)" = 2 ] || fail "a refused notification: HTML and plain text were not tried once each"
sleep 14
got=$(ctl calls | jq -r '[.[] | select(.path | endswith("/sendMessage"))][-1].data | .chat_id + "|" + .text')
set -- $(public second)
[ "$got" = "7 \"; touch /tmp/pwned5|a|b & <c> \"d\" \\ \$(touch /tmp/pwned1): $1:$2" ] || fail "notification: $got"
[ -z "$(vm 'ls /tmp/pwned* 2>/dev/null')" ] || fail "a token or comment was executed"
vm 'logread -e "ignoring the token"' | grep -q PATH || fail "token PATH accepted"
vm 'ubus call service list "{\"name\":\"natmap\"}"' | grep -q TOKEN && fail "a token is in procd's service list"
ok "notification: HTTP errors are retried, text and tokens arrive verbatim and are never executed"

# Refused (HTML and plain), then a newer mapping: the pending retry of the old one is dropped.
ctl fail '{"status": 401, "count": 2}' >/dev/null
vm '/etc/init.d/natmap restart second'
until_ok 10 mapped second || fail "no mapping"
sleep 4
[ "$(calls /sendMessage)" = 2 ] || fail "not refused twice"
vm '/etc/init.d/natmap restart second'
until_ok 10 mapped second || fail "no mapping"
sleep 20
[ "$(calls /sendMessage)" -le 2 ] || fail "a retry of a replaced mapping was sent"
[ "$(vm 'ps w | grep -c "[s]h /usr/lib/natmap/update.sh"')" = 0 ] || fail "update.sh still running"
ok "a retry stops when a newer mapping has replaced it"

vm 'uci batch <<"EOT"
set natmap.second.notify_enable=0
set natmap.second.ddns_enable=1
set natmap.second.ddns_script=/etc/natmap/ddns/Cloudflare
add_list natmap.second.ddns_tokens="TOKEN=t"
add_list natmap.second.ddns_tokens="ZONE_ID=z"
set natmap.second.ddns_a=web.example.com
set natmap.second.ddns_txt=web.example.com
set natmap.second.ddns_txt_content="addr={{ip}}:{{port}}"
set natmap.second.ddns_srv=web.example.com
set natmap.second.ddns_srv_serv=http
set natmap.second.ddns_https=web.example.com
EOT
uci commit natmap; '"$CHANGED"
sleep 3
until_ok 15 mapped second || fail "no mapping"
sleep 5
set -- $(public second)
vm '/etc/init.d/natmap restart second'
until_ok 15 mapped second || fail "no mapping"
sleep 5
set -- $(public second)
got=$(ctl records | jq -r '[.[] | select(.name | endswith("web.example.com"))] | sort_by(.type)[] |
	[.type, (.content // ""), (.data.port // ""), (.data.value // "")] | join(" ")')
[ "$got" = "A $1  
HTTPS   alpn=\"h2,http/1.1\" port=$2
SRV  $2 
TXT \"natmaptmgmt=; addr=$1:$2\"  " ] || fail "Cloudflare records: $got"
ok "Cloudflare: records behind the first page are updated, a second run adds no duplicates"

# The other scripts, with what update.sh passes; the notify ones answer to HTTPS through the mock.
ctl calls >/dev/null
for s in client/qBittorrent client/qBittorrent-announce_port client/Transmission client/Deluge; do
	vm "/etc/natmap/$s '{\"host\":\"203.0.113.1\",\"port\":4567,\"scheme\":\"http\",\"web_port\":8081,\"username\":\"u&\",\"password\":\"p\\\"w\"}' >/dev/null" ||
		fail "$s failed"
	ctl calls | jq -e --arg s "$s" 'any(.[]; (.path + .data) | test(
		{"client/qBittorrent": "setPreferences.*listen_port.*4567", "client/qBittorrent-announce_port": "setPreferences.*announce_port.*4567",
		 "client/Transmission": "peer-port.*4567", "client/Deluge": "listen_ports.*4567"}[$s]))' >/dev/null || fail "$s did not set the port"
	! vm "/etc/natmap/$s '{\"host\":\"203.0.113.1\",\"port\":4567,\"scheme\":\"http\",\"web_port\":9,\"username\":\"u\",\"password\":\"p\"}' >/dev/null 2>&1" ||
		fail "$s: success without a client"
done
for s in ntfy Pushbullet Pushover; do
	ctl calls >/dev/null
	vm "/etc/natmap/notify/$s '{\"text\":\"a \\\"b\\\" \\\\\",\"tokens\":\"TITLE='\''t'\'' TOPIC='\''x'\''\",\"custom_domain\":\"\"}'" || fail "$s failed"
	ctl calls | jq -e 'any(.[]; (.data.message // .data.body) == "a \"b\" \\")' >/dev/null || fail "$s: text mangled"
	ctl fail '{"status": 403, "count": 1}' >/dev/null
	! vm "/etc/natmap/notify/$s '{\"text\":\"a\",\"tokens\":\"\"}' 2>/dev/null" || fail "$s: success on HTTP 403"
done
ok "client and notify scripts: port and text arrive, errors are reported"

p1=$(pid item1)
vm 'uci delete natmap.second; uci commit natmap; '"$CHANGED; sleep 3"
[ -z "$(pid second)" ] && [ "$(pid item1)" = "$p1" ] || fail "deleting one item touched another"
ok "deleting one item stops only that item"

vm '/etc/init.d/natmap stop; sleep 1; ubus call network.interface.wan6 down; ubus call network.interface.wan6 up; sleep 5'
[ -z "$(pid item1)" ] || fail "an interface event started a stopped service"
vm '/etc/init.d/natmap start'
until_ok 20 mapped item1 || fail "no mapping after a restart"
ok "a stopped service stays stopped"

vm "uci batch <<EOT
set natmap_bot.main.enable=1
set natmap_bot.main.token=1:TEST
set natmap_bot.main.api_url=$CTL
set natmap_bot.main.network=lan
delete natmap_bot.main.user
add_list natmap_bot.main.user=4242
delete natmap_bot.main.deny
add_list natmap_bot.main.deny=192.168.1.66
EOT
uci commit natmap_bot; /etc/init.d/natmap-bot enable; /etc/init.d/natmap-bot restart" 2>/dev/null
until_ok 10 vm 'pgrep -f sbin/natmap-bot' || fail "bot not running"
sleep 3
python3 -I "$NM/check_bot.py" "$CTL" $SSH || fail "bot"
vm 'logread -e natmap-bot' | grep -q '1:TEST' && fail "the bot token is in the log"
ok "bot: token not in the log"

vm 'uci set natmap_bot.main.api_url=https://203.0.113.1:8443; uci commit natmap_bot; /etc/init.d/natmap-bot restart'
until_ok 15 vm 'logread -e natmap-bot | tail -n 1 | grep -q certificate' || fail "bot: no certificate error"
[ "$(ctl calls | jq length)" = 0 ] || fail "bot: sent the token to a server with an untrusted certificate"
ok "bot: an untrusted API certificate is refused"
vm "uci set natmap_bot.main.api_url=$CTL; uci commit natmap_bot; /etc/init.d/natmap-bot restart; sleep 5"

vm 'for p in $(pidof natmap) $(pgrep -f sbin/natmap-bot); do
	echo "memory: $(tr "\0" " " < /proc/$p/cmdline | cut -c1-40): $(grep -E "VmRSS|RssAnon" /proc/$p/status | tr -s "\t \n" " ")"; done'

vm 'rm -f /usr/sbin/natmap-curl; /etc/init.d/natmap-bot stop; /etc/init.d/natmap stop
uci set network.mgmt.proto=dhcp; uci delete network.mgmt.ipaddr; uci delete network.mgmt.netmask
uci set network.wan.defaultroute=0; uci commit network; /etc/init.d/network reload'
pkill -f "$NM/mock.py" || true
