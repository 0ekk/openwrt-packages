# stuntman-client assertions, sourced by `test/lab.sh check` (vm, ok, fail, D and TOP come from lab.sh).
printf '%s\n' '#include <boost/crc.hpp>' '#include <boost/assert.hpp>' '#include <boost/scoped_array.hpp>' \
	'#include <boost/scoped_ptr.hpp>' '#include <boost/shared_ptr.hpp>' \
	'int main() { boost::crc_32_type c; c.process_bytes("12345", 5); c.process_bytes("6789", 4);' \
	'return c.checksum() != 0xcbf43926; }' > "$D/crc.cpp"
g++ -Wall -Werror -I "$TOP/package/stuntman/files" -o "$D/crc" "$D/crc.cpp" && "$D/crc" || fail "boost stand-ins"
ok "boost stand-ins compile, CRC-32 check value"

out=$(vm 'stunclient --protocol udp --mode full 203.0.113.1 3478') || true
echo "$out" | grep -q '^Binding test: success' && echo "$out" | grep -q '^Behavior test: success' &&
	echo "$out" | grep -q '^Nat behavior: Direct Mapping' || fail "stunclient: $out"
ok "stunclient: binding and behavior test"

vm '/usr/libexec/natmap/natcheck.sh 203.0.113.1:3478 203.0.113.1:3478 34450 /tmp/natmap-natBehavior >/dev/null;
	grep -q "Direct Mapping" /tmp/natmap-natBehavior' || fail "NAT check of luci-app-natmapt"
ok "NAT check of luci-app-natmapt"
