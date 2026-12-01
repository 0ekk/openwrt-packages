# netdata-ssl assertions, sourced by `test/lab.sh check` (vm, ok, fail and D come from lab.sh).
nd_info() {
	ip netns exec fcl-lan curl -fsS -m 5 --cacert "$D/netdata.crt" https://192.168.1.1:19999/api/v1/info
}
# The daemon's PID. pidof also finds the init script, which is named netdata too.
nd_pid() {
	vm "pgrep -f '^/usr/sbin/netdata -D'"
}
vm '/etc/init.d/netdata stop; uci -q delete netdata.@netdata[0].nginx_support; uci -q delete netdata.@netdata[0].auth
	uci set netdata.@netdata[0].enabled=0; uci commit netdata; /etc/init.d/netdata restart; sleep 2' >/dev/null 2>&1
[ -z "$(nd_pid)" ] || fail "runs although disabled"
vm 'uci show netdata' | grep -q user_passwd && fail "default password in the config"
ok "disabled: not running"

vm 'netdata -W buildinfo 2>&1' | grep -q 'Native HTTPS: *YES' || fail "built without HTTPS"
vm 'ldd /usr/sbin/netdata' | grep -q libsqlite3 || fail "SQLite is not the system library"
ok "HTTPS, system SQLite"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=netdata \
	-addext subjectAltName=IP:192.168.1.1 -keyout "$D/netdata.key" -out "$D/netdata.crt" 2>/dev/null
vm 'umask 077; cat > /etc/netdata/cert.key' < "$D/netdata.key"
vm 'cat > /etc/netdata/cert.crt' < "$D/netdata.crt"
vm 'uci set netdata.@netdata[0].enabled=1; uci set netdata.@netdata[0].enable_ssl=1; uci commit netdata; /etc/init.d/netdata restart'
i=0
until info=$(nd_info 2>/dev/null); do
	i=$((i + 1))
	[ $i -lt 20 ] || { nd_info; fail "no HTTPS answer"; }
	sleep 1
done
echo "$info" | jq -e '.version == "v1.33.1"' >/dev/null || fail "version: $info"
ok "HTTPS with a verified certificate from the LAN"

ll=$(vm "ip -6 addr show br-lan scope link" | sed -nE 's/.*inet6 (fe80:[0-9a-f:]+).*/\1/p' | head -1)
for a in "[$ll%25fcl-tap0]" "[fd00:1::1]"; do
	ip netns exec fcl-lan curl -fsSk -m 5 -o /dev/null "https://$a:19999/api/v1/info" || fail "denied over IPv6: $a"
done
ok "HTTPS over IPv6 link-local and ULA from the LAN"

i=0
until nd_charts=$(ip netns exec fcl-lan curl -fsS -m 10 --cacert "$D/netdata.crt" https://192.168.1.1:19999/api/v1/charts) &&
	echo "$nd_charts" | jq -e '.charts | has("system.cpu")' >/dev/null; do
	i=$((i + 1))
	[ $i -lt 20 ] || fail "no charts"
	sleep 1
done
echo "$nd_charts" | jq -e '.memory_mode == "alloc" and .history >= 1800 and .history < 2000' >/dev/null ||
	fail "memory settings: $(echo "$nd_charts" | jq -c '[.memory_mode, .history]')"
vm 'test $(($(wc -c < /var/cache/netdata/netdata-meta.db-wal) / 1024)) -lt 1024 && ! pgrep -f "[t]c-qos-helper"' >/dev/null ||
	fail "SQLite log or tc plugin"
ok "memory settings: one hour in plain memory, small SQLite log, no tc script"

p=$(nd_pid)
vm 'echo "# changed" >> /etc/netdata/netdata.conf; /etc/init.d/netdata start; sleep 3; sed -i "/^# changed/d" /etc/netdata/netdata.conf'
[ "$(nd_pid)" != "$p" ] || fail "start after a change does not restart netdata"
ok "start restarts netdata when its files changed"

out=$(vm 'apk add netdata 2>&1') && fail "official netdata installed next to netdata-ssl"
vm 'apk list -I 2>/dev/null' | grep -q '^netdata-1' && fail "official netdata installed: $out"
ok "official netdata is refused"

vm 'uci set netdata.@netdata[0].nginx_support=1; uci set netdata.@netdata[0].auth=1; uci commit netdata
	/etc/init.d/netdata restart 2>/dev/null
	grep -q "^[[:space:]]*auth_basic_user_file" /etc/nginx/conf.d/netdata.locations && ! grep -q . /etc/nginx/conf.d/netdata.htpasswd' ||
	fail "nginx auth without a password does not deny everyone"
ok "nginx auth without a password hash: no known password"

vm 'uci -q delete netdata.@netdata[0].nginx_support; uci -q delete netdata.@netdata[0].auth
	uci set netdata.@netdata[0].enabled=0; uci commit netdata; /etc/init.d/netdata stop'
