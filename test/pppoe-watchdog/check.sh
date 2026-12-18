# pppoe-watchdog assertions, sourced by `test/lab.sh check` (vm, ok, fail, D and TOP come from lab.sh).
# Timeout 30 s and at most 1 reboot instead of 180 s and 3. The ISP goes away with the WAN tap.
wd_addr() {
	vm 'ifstatus wan | jsonfilter -e "@[\"ipv4-address\"][0].address"' >/dev/null 2>&1
}

# wd_poll SECONDS [CONDITION]: follows the VM through reboots, stops early once CONDITION (eval) holds.
# WD_BOOTS counts reboots, WD_STATE is the reboot count file (- for none), $D/wd.log collects the log.
wd_poll() {
	wd_end=$(($(date +%s) + $1))
	while [ "$(date +%s)" -lt "$wd_end" ]; do
		if wd_out=$(vm 'cut -d. -f1 /proc/uptime; cat /etc/pppoe-watchdog.reboots 2>/dev/null || echo -; logread -e pppoe-watchdog' 2>/dev/null); then
			wd_up=$(echo "$wd_out" | sed -n 1p)
			[ "$wd_up" -ge "$WD_UP" ] || WD_BOOTS=$((WD_BOOTS + 1))
			WD_UP=$wd_up
			WD_STATE=$(echo "$wd_out" | sed -n 2p)
			echo "$wd_out" | sed 1,2d >> "$D/wd.log"
		fi
		if [ $# -gt 1 ] && eval "$2"; then
			return 0
		fi
		sleep 3
	done
}

# wd_count TEXT: log lines with TEXT that were not there before this test.
wd_count() {
	sort -u "$D/wd.log" | grep -vxF -f "$D/wd.base" | grep -c "$1" || true
}

# mgmt's DHCP default route would count as a backup WAN and stop every reboot: off while this suite runs
# (also across its reboots). ssh needs only mgmt's subnet.
vm 'uci set network.mgmt.defaultroute=0 && uci commit network && ip route del default dev eth2 2>/dev/null; true'
vm 'uci set pppoe-watchdog.main.timeout=30 && uci set pppoe-watchdog.main.max_reboots=1 && uci commit pppoe-watchdog &&
	rm -f /etc/pppoe-watchdog.reboots && /etc/init.d/pppoe-watchdog enable && /etc/init.d/pppoe-watchdog restart'
vm 'logread -e pppoe-watchdog' > "$D/wd.base" || true
: > "$D/wd.log"
WD_BOOTS=0 WD_STATE=- WD_UP=$(vm 'cut -d. -f1 /proc/uptime')
wd_addr || fail "setup: wan has no IPv4 address"

wd_poll 45
[ "$(wd_count re-dialing)" = 0 ] && [ "$WD_STATE" = - ] && [ "$WD_BOOTS" = 0 ] || fail "wan up: the watchdog acted"
ok "wan up: no action"

# A backup WAN, here any default route on a device (br-lan): re-dials only, no reboot.
vm 'ip route add default dev br-lan metric 50'
wd_n=$(wd_count re-dialing)
ip -n fcl-wan link set fcl-tap1 down
wd_poll 150 '[ "$(wd_count re-dialing)" -ge $((wd_n + 2)) ]'
vm 'ip route del default dev br-lan metric 50'
[ "$WD_BOOTS" = 0 ] && [ "$WD_STATE" = - ] || fail "backup route: $WD_BOOTS reboots, count file '$WD_STATE', expected 0 and none"
[ "$(wd_count re-dialing)" -ge $((wd_n + 2)) ] || fail "backup route: fewer than 2 re-dials"
ok "another default route up: re-dials only, no reboot"

# The ISP is still gone; without the backup route the next step is the reboot.
wd_poll 200 '[ "$WD_BOOTS" -ge 1 ]'
[ "$(wd_count re-dialing)" -ge 1 ] || fail "ISP gone: no re-dial before the reboot"
[ "$WD_BOOTS" = 1 ] && [ "$WD_STATE" = 1 ] || fail "ISP gone: $WD_BOOTS reboots, count file '$WD_STATE', expected 1 and 1"
ok "ISP gone: re-dial after 30 s, reboot after 30 s more, count kept across the reboot"

wd_poll 80
[ "$WD_BOOTS" = 1 ] || fail "max_reboots 1: rebooted again"
[ "$(wd_count re-dialing)" -ge 2 ] || fail "max_reboots 1: no re-dial after the reboot"
ok "max_reboots reached: re-dials only"

ip -n fcl-wan link set fcl-tap1 up
wd_poll 90 wd_addr
wd_addr || fail "ISP back: wan got no IPv4 address"
wd_poll 15
[ "$(wd_count 'again after 1 watchdog reboot')" -ge 1 ] && [ "$WD_STATE" = - ] || fail "ISP back: reboot count not cleared and logged"
ok "ISP back: address, reboot count cleared and logged"

wd_n=$(wd_count re-dialing)
vm 'ifdown wan'
wd_poll 45
[ "$(wd_count re-dialing)" = "$wd_n" ] || fail "ifdown wan: the watchdog re-dialed"
vm 'ifup wan'
wd_poll 60 wd_addr
wd_addr || fail "ifup wan: no IPv4 address"
ok "ifdown wan: no action while down on purpose"

# Defaults again, stopped: later suites must not see a reboot. mgmt's default route back for apk.
vm 'uci set pppoe-watchdog.main.timeout=180 && uci set pppoe-watchdog.main.max_reboots=3 && uci commit pppoe-watchdog &&
	/etc/init.d/pppoe-watchdog stop && uci delete network.mgmt.defaultroute && uci commit network'
vm '(sleep 1; ifup mgmt) >/dev/null 2>&1 &'
sleep 10
