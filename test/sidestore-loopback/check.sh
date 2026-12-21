# luci-app-sidestore-loopback assertions, sourced by `test/lab.sh check` (vm, ok, fail, D and TOP come from lab.sh).
# The LAN client (netns fcl-lan) connects to 10.7.0.1:49152. The router must reflect the connection to the
# client's own listener, which then sees 10.7.0.1 as its peer. Settings change as in LuCI, through rpcd's uci object,
# which sends config.change itself (reload_config skips a config that was added since its last run).
ssl_set() {
	vm "ubus call uci set '{\"config\":\"sidestore_loopback\",\"section\":\"main\",\"values\":{\"enabled\":\"$1\"}}' &&
		ubus call uci commit '{\"config\":\"sidestore_loopback\"}' && sleep 2"
}
ssl_connect() {
	ip netns exec fcl-lan python3 -I -c 'import socket
l = socket.create_server(("", 49152))
l.settimeout(5)
c = socket.create_connection(("10.7.0.1", 49152), timeout=5)
s, peer = l.accept()
c.sendall(b"ping")
assert peer[0] == "10.7.0.1" and s.recv(4) == b"ping", peer' 2>/dev/null
}

vm 'nft list table ip sidestore' >/dev/null 2>&1 && fail "sidestore table present while disabled"
ok "disabled by default: no sidestore table"

ssl_set 1
vm 'nft list table ip sidestore' | grep -q 'ip daddr 10.7.0.1 counter' || fail "no loopback rule after enabling"
ssl_connect || fail "LAN client did not reach its own listener through 10.7.0.1"
ok "LAN client reaches its own listener through 10.7.0.1, peer 10.7.0.1"

vm 'fw4 reload' >/dev/null 2>&1
vm 'nft list table ip sidestore' >/dev/null 2>&1 || fail "fw4 reload removed the sidestore table"
ssl_connect || fail "loopback after fw4 reload"
ok "the rule survives fw4 reload"

ssl_set 0
vm 'nft list table ip sidestore' >/dev/null 2>&1 && fail "sidestore table left after disabling"
ssl_connect && fail "10.7.0.1 still answers after disabling"
ok "disabling removes the table and the loopback"
