# Sourced by test/lab.sh check: capture of a LAN client with luci-app-mitmproxy, against a web server
# with a certificate of a lab CA on the lab's "internet". Needs curl, openssl, wg and jq on the host.
M=$D/mitm
rm -rf "$M"
mkdir -p "$M"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj '/CN=Lab CA' -keyout "$M/ca.key" -out "$M/ca.crt" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj '/CN=site.lab' -keyout "$M/site.key" -out "$M/site.csr" 2>/dev/null
echo 'subjectAltName=DNS:site.lab,DNS:www.site.lab,DNS:other.lab,DNS:pinned.lab,DNS:mitm.it,IP:203.0.113.1,IP:2001:db8:b::1' > "$M/ext"
openssl x509 -req -in "$M/site.csr" -CA "$M/ca.crt" -CAkey "$M/ca.key" -days 30 -extfile "$M/ext" -out "$M/site.crt" 2>/dev/null
pkill -f test/mitmproxy/server.py || true
ip netns exec fcl-wan python3 -I "$TOP/test/mitmproxy/server.py" "$M/site.crt" "$M/site.key" 203.0.113.1 2001:db8:b::1 >/dev/null 2>&1 &
mitm_server=$!
sleep 1
vm 'f=/etc/ssl/certs/ca-certificates.crt; sed -i "/^# Lab CA for mitmproxy/,\$d" $f; { echo "# Lab CA for mitmproxy"; cat; } >> $f' < "$M/ca.crt"
# The router looks up the host that a rule names.
vm '/etc/init.d/log restart; rm -rf /tmp/mitmproxy-captures; grep -q site.lab /etc/hosts || echo "203.0.113.1 site.lab" >> /etc/hosts'
wan=$(vm 'ifstatus wan' | jq -r '."ipv4-address"[0].address')
mac=$(ip -n fcl-lan -j link show fcl-tap0 | jq -r '.[0].address')

mitm() { # <method> [arguments]
	vm "ubus call luci.mitmproxy $1 '${2:-{\}}'"
}
status() { # <jq filter>
	mitm status | jq -r "$1"
}
# LuCI saves through rpcd, which also sends the event that reloads the service.
settings() { # <section> <values>
	vm "ubus call uci set '{\"config\":\"mitmproxy\",\"section\":\"$1\",\"values\":$2}' && ubus call uci commit '{\"config\":\"mitmproxy\"}'"
	sleep 5
}
until_status() { # <seconds> <jq condition>
	i=0
	until [ "$(status "$2")" = true ]; do
		i=$((i + 1))
		[ $i -lt "$1" ] || { mitm status >&2; vm 'logread | tail -n 20' >&2; fail "mitmproxy: no status with $2"; }
		sleep 1
	done
}
get() { # <name> <path> [curl arguments]: from the LAN client
	n=$1 p=$2
	shift 2
	ip netns exec fcl-lan curl -s -m 20 --resolve "$n:443:203.0.113.1" --resolve "$n:80:203.0.113.1" "$@" "$p"
}
issuer() { # <name>: who signed the certificate that the LAN client sees
	get "$1" "https://$1/" -kv -o /dev/null 2>&1 | sed -n 's/.*issuer: //p' | grep -oE 'Lab CA|mitmproxy' | head -n 1
}
# The records as mitmweb has them.
flows() { # <jq filter>
	vm "uclient-fetch -q -O - --header='Authorization: Bearer $(status .token)' http://127.0.0.1:18081/flows" | jq -r "$1"
}

[ "$(status .running)" = false ] || fail "mitmproxy runs after the installation"
mitm start | grep -q 'Choose a device' || fail "a capture starts without a device"
[ "$(issuer site.lab)" = "Lab CA" ] || fail "no direct connection before the capture"
for c in mitmproxy mitmdump mitmweb; do
	vm "$c --version" | grep -q '^Mitmproxy: 12' || fail "$c does not run"
done
ok "mitmproxy runs, nothing is captured before a device is chosen"

settings main "{\"device\":[\"$mac\"]}"
mitm start >/dev/null
until_status 60 '.capture == true'
vm 'cat /etc/mitmproxy/mitmproxy-ca-cert.pem' > "$M/mitm.pem"
get site.lab http://site.lab/plain | jq -e '.path == "/plain"' >/dev/null || fail "HTTP through mitmproxy"
get site.lab https://site.lab/tls --cacert "$M/mitm.pem" -v > "$M/tls" 2>&1 || true
grep -q '"path": "/tls"' "$M/tls" || { cat "$M/tls" >&2; fail "HTTPS through mitmproxy"; }
ip netns exec fcl-lan curl -s -m 20 --cacert "$M/mitm.pem" 'https://[2001:db8:b::1]/six' | jq -e '.path == "/six"' >/dev/null || fail "HTTPS over IPv6"
# Devices on a real network have public IPv6 addresses, unlike the lab's client.
vm 'ip addr add 2000:1::1/64 dev br-lan'
ip -n fcl-lan addr add 2000:1::2/64 dev fcl-tap0 nodad
sleep 3
ip netns exec fcl-lan curl -s -m 20 --interface 2000:1::2 --cacert "$M/mitm.pem" 'https://[2001:db8:b::1]/public' |
	jq -e '.path == "/public"' >/dev/null || fail "HTTPS from a public IPv6 address"
ip -n fcl-lan addr del 2000:1::2/64 dev fcl-tap0
vm 'ip addr del 2000:1::1/64 dev br-lan'
sleep 1
[ "$(flows '[.[].request.path] | sort | join(" ")')" = "/plain /public /six /tls" ] || fail "recorded: $(flows '[.[].request.path] | join(" ")')"
[ "$(status .left)" -gt 3500 ] || fail "no time limit"
ok "HTTP and HTTPS of the chosen device are recorded, over IPv4 and IPv6"

# Redirected connections end on the router. fw4 lets 25 new ones per second in, for all of its services:
# a page with many connections must neither be slowed down by that nor lock out LuCI.
ip netns exec fcl-lan python3 -Ic '
import socket, sys, threading, time
slow = []
def connect(address):
    start = time.monotonic()
    try:
        socket.create_connection(address, 5).close()
    except OSError:
        pass
    if time.monotonic() - start > 0.8:
        slow.append(address)
threads = [threading.Thread(target=connect, args=(("203.0.113.1", 80),)) for i in range(150)]
threads.append(threading.Thread(target=connect, args=(("192.168.1.1", 80),)))
for t in threads:
    t.start()
    time.sleep(0.004)
for t in threads:
    t.join()
luci = ("192.168.1.1", 80) in slow
sys.exit(f"{len(slow)} of 151 connections were held up, LuCI: {luci}" if slow else 0)' ||
	fail "the SYN limit applies to captured connections"
ok "many connections at once do not use up the SYN limit of the router"

# OpenClash marks the same connections for its own routing table and redirects them at dstnat.
vm 'nft -f - && for f in -4 -6; do ip $f rule add fwmark 0x162 lookup 354 pref 1888; ip $f route add unreachable default table 354; done' <<-'EOF'
	table inet lab_other {
		chain other_mark {
			type filter hook prerouting priority mangle; policy accept;
			iifname "br-lan" fib daddr type != local counter meta mark set 0x162
		}
		chain other_dstnat {
			type nat hook prerouting priority dstnat; policy accept;
			iifname "br-lan" meta l4proto tcp fib daddr type != local counter redirect to :9
		}
	}
EOF
for u in https://203.0.113.1/other4 'https://[2001:db8:b::1]/other6'; do
	ip netns exec fcl-lan curl -s -m 10 --cacert "$M/mitm.pem" "$u" | grep -q '"path": "/other' || fail "$u with other marks and redirects"
done
vm 'nft delete table inet lab_other; for f in -4 -6; do ip $f rule del pref 1888; ip $f route flush table 354; done'
ok "marks and redirects of other software do not get in the way"

# QUIC gets an ICMP error, so that clients turn to TCP at once.
ip netns exec fcl-lan python3 -Ic '
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(3)
s.connect(("203.0.113.1", 443))
s.send(b"x")
try:
    s.recv(1)
except ConnectionRefusedError:
    pass' || fail "UDP port 443 is not rejected"
ok "QUIC is rejected"

code=$(vm "uclient-fetch -q -O /dev/null http://127.0.0.1:18081/ 2>&1; echo \$?")
[ "$code" != 0 ] || fail "mitmweb answers without the token"
vm "uclient-fetch -q --no-check-certificate -O - --header='Authorization: Bearer $(status .token)' https://127.0.0.1:18082/state" |
	grep -q '"version"' || fail "mitmweb over HTTPS"
for u in "$wan:18080" "$wan:18081" '[2001:db8:a::10]:18080' '[2001:db8:a::10]:18081'; do
	rc=0
	ip netns exec fcl-wan curl -s -m 5 -o /dev/null "http://$u/" || rc=$?
	[ $rc = 7 ] || fail "$u is not refused on the WAN: curl exit status $rc"
done
ok "mitmweb needs the token and has HTTPS; it and the proxy port are closed on the WAN"

# A client with a pinned certificate only trusts the real one.
for i in 1 2 3; do
	if pinned=$(get pinned.lab https://pinned.lab/pin --cacert "$M/ca.crt"); then break; fi
	sleep 1
done
echo "$pinned" | jq -e '.path == "/pin"' >/dev/null || fail "a pinned host is not bypassed"
[ "$i" = 3 ] || fail "bypassed at attempt $i"
until_status 10 '[.bypassed[].host] == ["pinned.lab"]'
[ "$(issuer site.lab)" = mitmproxy ] || fail "another host is bypassed too"
# Chrome tries https://mitm.it before the certificate is installed: a bypass would lead to the real site.
for i in 1 2 3; do
	get mitm.it https://mitm.it/ --cacert "$M/ca.crt" >/dev/null && fail "mitm.it is bypassed at attempt $i"
done
sleep 3
[ "$(status '[.bypassed[].host] | index("mitm.it")')" = null ] || fail "mitm.it is on the bypass list"
# A browser keeps its connections open, so clear has to cut the direct ones, and only these.
hold() { # <name>
	ip netns exec fcl-lan openssl s_client -connect 203.0.113.1:443 -servername "$1" -ign_eof </dev/null >"$M/held-$1" 2>&1 &
}
hold pinned.lab
direct=$!
hold site.lab
decrypted=$!
sleep 2
grep -q 'issuer=.*Lab CA' "$M/held-pinned.lab" && grep -q 'issuer=.*mitmproxy' "$M/held-site.lab" || fail "open connections"
mitm clear >/dev/null
until_status 10 '.flows == 0 and .bypassed == []'
kill -0 $direct 2>/dev/null && fail "clear leaves a direct connection open"
kill $decrypted || fail "clear cuts a decrypted connection"
[ "$(issuer pinned.lab)" = mitmproxy ] || fail "clear does not end the bypass"
ok "a host that rejects the certificate twice is bypassed until the records are cleared"

settings main '{"allow_host":["site.lab"]}'
get mitm.it http://mitm.it/cert/pem | cmp -s - "$M/mitm.pem" || fail "no certificate from mitm.it"
[ "$(issuer other.lab)" = "Lab CA" ] || fail "a host outside the scope is decrypted"
[ "$(issuer www.site.lab)" = mitmproxy ] || fail "a subdomain in the scope is not decrypted"
settings main '{"allow_host":"","ignore_host":["www.site.lab"]}'
[ "$(issuer www.site.lab)" = "Lab CA" ] || fail "an excluded host is decrypted"
[ "$(issuer other.lab)" = mitmproxy ] || fail "the scope is still in use"
ok "domain scope, changed during the capture"

vm 'mkdir -p /tmp/mitm-local && echo local-answer > /tmp/mitm-local/a.txt
uci -q batch <<-EOF
	set mitmproxy.r1=rule
	set mitmproxy.r1.type=block
	set mitmproxy.r1.filter="~u /blocked"
	set mitmproxy.r1.status=418
	set mitmproxy.r2=rule
	set mitmproxy.r2.type=header
	set mitmproxy.r2.filter="~q"
	set mitmproxy.r2.header=X-Lab
	set mitmproxy.r2.value="a/b|c"
	set mitmproxy.r3=rule
	set mitmproxy.r3.type=body
	set mitmproxy.r3.filter="~s"
	set mitmproxy.r3.regex=original
	set mitmproxy.r3.value=changed
	set mitmproxy.r4=rule
	set mitmproxy.r4.type=map_remote
	set mitmproxy.r4.url="https://other.lab/old"
	set mitmproxy.r4.target="https://site.lab/new"
	set mitmproxy.r5=rule
	set mitmproxy.r5.type=map_local
	set mitmproxy.r5.url="https://site.lab/files/"
	set mitmproxy.r5.file=/tmp/mitm-local
	set mitmproxy.r6=rule
	set mitmproxy.r6.name=broken
	set mitmproxy.r6.type=block
	set mitmproxy.r6.filter="~nonsense ("
	set mitmproxy.r6.status=403
	set mitmproxy.r7=rule
	set mitmproxy.r7.enabled=0
	set mitmproxy.r7.type=block
	set mitmproxy.r7.filter="~all"
	set mitmproxy.r7.status=403
EOF'
settings main '{"ignore_host":""}'
[ "$(get site.lab https://site.lab/blocked -k -o /dev/null -w '%{http_code}')" = 418 ] || fail "block rule"
get site.lab https://site.lab/x -k | jq -e '.headers["X-Lab"] == "a/b|c" and .secret == "changed"' >/dev/null || fail "header and body rules"
get other.lab https://other.lab/old1 -k | jq -e '.path == "/new1" and .headers.Host == "site.lab"' >/dev/null || fail "map_remote rule"
[ "$(get site.lab https://site.lab/files/a.txt -k)" = local-answer ] || fail "map_local rule"
[ "$(status '.errors | length')" = 1 ] && status '.errors[0]' | grep -q '^Rule broken is not used' || fail "broken rule: $(status .errors)"
vm 'for r in 1 2 3 4 5 6 7; do uci delete mitmproxy.r$r; done'
settings main '{"max_flows":"10"}'
get site.lab https://site.lab/x -k | jq -e '.secret == "original"' >/dev/null || fail "deleted rules still work"
ok "rules: block, header, body, other URL, local file; a broken rule is reported and skipped"

for i in $(seq 15); do get site.lab "https://site.lab/n$i" -k -o /dev/null; done
until_status 10 '.flows == 10'
[ "$(flows '.[-1].request.path')" = /n15 ] || fail "the newest record is gone"
ok "the oldest records are dropped at the limit"

# A stopped process stands for one that hangs.
vm 'kill -STOP $(pgrep -f "[m]itmweb --no-web")'
sleep 32
[ "$(issuer site.lab)" = "Lab CA" ] || fail "no direct connections while mitmproxy hangs"
vm 'kill -CONT $(pgrep -f "[m]itmweb --no-web")'
sleep 4
[ "$(issuer site.lab)" = mitmproxy ] || fail "the capture does not continue"
vm 'kill -KILL $(pgrep -f "[m]itmweb --no-web")'
sleep 8
until_status 60 '.capture == true'
[ "$(issuer site.lab)" = mitmproxy ] || fail "the capture does not continue after a crash"
ok "fails open: direct connections while mitmproxy hangs, and it recovers from a crash"

settings main '{"save":"har"}'
get site.lab https://site.lab/saved -k >/dev/null
vm 'echo "{\"capture\":true,\"until\":$(($(date +%s) + 4))}" > /var/run/mitmproxy/state.json; ubus call service signal "{\"name\":\"mitmproxy\",\"signal\":1}"'
sleep 3
[ "$(status .capture)" = true ] || fail "stopped too early"
until_status 10 '.capture == false and .flows > 0'
vm 'nft list table inet mitmproxy' >/dev/null 2>&1 && fail "the rules are still there"
[ "$(issuer site.lab)" = "Lab CA" ] || fail "no direct connection after the time limit"
f=$(mitm files | jq -r '.files[0].name')
vm "cat /tmp/mitmproxy-captures/$f" | jq -e '[.log.entries[].request.url] | index("https://site.lab/saved") != null' >/dev/null || fail "saved HAR file"
mitm remove '{"name":"../../etc/passwd"}' | grep -q 'Not a saved' || fail "remove takes any path"
mitm remove "{\"name\":\"$f\"}" >/dev/null
[ "$(mitm files | jq '.files | length')" = 0 ] || fail "remove"
ok "the time limit ends the capture and saves a HAR file"

# A phone outside: its own namespace, with the tunnel's UDP socket on the ISP's side.
settings main '{"device":"","save":"flows"}'
settings wireguard "{\"enabled\":\"1\",\"endpoint\":\"$wan\"}"
[ -z "$(vm 'nft list set inet fw4 mitmproxy_udp' 2>/dev/null | grep 51830)" ] || fail "the WireGuard port is open without a capture"
mitm start >/dev/null
until_status 20 '.wireguard != null'
status .wireguard > "$M/phone.conf"
grep -qx "Endpoint = $wan:51830" "$M/phone.conf" || fail "client configuration: $(cat "$M/phone.conf")"
ip netns del fcl-phone 2>/dev/null || true
ip netns add fcl-phone
ip -n fcl-wan link add mitm-wg type wireguard
grep -vE '^(Address|DNS|MTU) ' "$M/phone.conf" > "$M/wg.conf"
ip netns exec fcl-wan wg setconf mitm-wg "$M/wg.conf"
ip -n fcl-wan link set mitm-wg netns fcl-phone
ip -n fcl-phone link set lo up
ip -n fcl-phone addr add 10.0.0.1/32 dev mitm-wg
ip -n fcl-phone addr add fd00::1/128 dev mitm-wg nodad
ip -n fcl-phone link set mitm-wg mtu 1280 up
ip -n fcl-phone route add default dev mitm-wg
ip -n fcl-phone -6 route add default dev mitm-wg
phone() {
	ip netns exec fcl-phone curl -s -m 15 --cacert "$M/mitm.pem" "$@"
}
phone https://203.0.113.1/wg4 | jq -e '.path == "/wg4"' >/dev/null || fail "HTTPS through WireGuard"
phone 'https://[2001:db8:b::1]/wg6' | jq -e '.path == "/wg6"' >/dev/null || fail "HTTPS over IPv6 through WireGuard"
flows '[.[].request.path] | join(" ")' | grep -q '/wg4 /wg6' || fail "WireGuard records"
vm '/etc/init.d/firewall reload' >/dev/null 2>&1
sleep 12
phone https://203.0.113.1/wg-reload | grep -q wg-reload || fail "WireGuard after a firewall reload"
[ "$(vm 'nft list chain inet fw4 input' | grep -c mitmproxy_udp)" = 1 ] || fail "WireGuard firewall rule: not once"
[ "$(vm 'nft list chain inet fw4 input' | grep -c mitmproxy_tcp)" = 1 ] || fail "proxy port firewall rule: not once"
mitm stop >/dev/null
until_status 10 '.capture == false'
[ -z "$(vm 'nft list set inet fw4 mitmproxy_udp' | grep 51830)" ] || fail "the WireGuard port is still open"
phone https://203.0.113.1/late >/dev/null && fail "the tunnel works without a capture"
ip netns del fcl-phone
ok "a remote device through WireGuard, over IPv4 and IPv6, only during a capture"

mitm shutdown >/dev/null
until_status 10 '.running == false'
vm 'logread | grep -E "mitmproxy.*(Traceback|Error:)"' && fail "errors in the log"
settings wireguard '{"enabled":"0","endpoint":""}'
kill $mitm_server
ok "shutdown"
