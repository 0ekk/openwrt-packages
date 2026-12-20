# vowifi assertions, sourced by `test/lab.sh check` (vm, ok, fail, D and TOP come from lab.sh).
# No modem and no carrier in the lab: fake-sms_tool answers AUTHENTICATE with Milenage (usim.uc and milenage.uc, keys
# of 3GPP TS 35.208 test set 1), and a lab ePDG, the package's own charon with eap-aka-3gpp and the same keys, runs in
# netns epdg of the VM at 198.51.100.2 (veth). It routes to netns ims behind it, where the lab P-CSCF (pcscf.uc)
# listens on 10.46.1.1 and fd46:1::1: a separate namespace, as the ePDG must forward the inner ESP of sec-agree
# rather than deliver it to itself.
VW=$TOP/test/vowifi
LM=$TOP/test/lte-modem
. "$LM/lib.sh"
E=$D/epdg
rm -rf "$E"
mkdir -p "$E"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$E/ca.key" -out "$E/ca.pem" \
	-days 2 -subj /CN=lab-ca 2> /dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$E/epdg.key" -out "$E/epdg.csr" \
	-subj /CN=epdg.lab 2> /dev/null
echo subjectAltName=DNS:ims > "$E/ext"
openssl x509 -req -in "$E/epdg.csr" -CA "$E/ca.pem" -CAkey "$E/ca.key" -CAcreateserial -out "$E/epdg.pem" \
	-days 2 -extfile "$E/ext" 2> /dev/null
cp "$VW/epdg-strongswan.conf" "$E/strongswan.conf"
cp "$VW/epdg-swanctl.conf" "$E/swanctl.conf"
cp "$VW/milenage.uc" "$VW/usim.uc" "$VW/pcscf.uc" "$E/"

vm 'apk add kmod-veth openssl-util > /dev/null'
vm 'cat > /usr/bin/fake-sms_tool && chmod 755 /usr/bin/fake-sms_tool' < "$TOP/test/lte-modem/fake-sms_tool"
tar -C "$E" -cf - ca.pem epdg.pem epdg.key strongswan.conf swanctl.conf milenage.uc usim.uc pcscf.uc |
	vm 'cat > /tmp/epdg.tar'
vm sh -s << 'EOF'
/etc/init.d/vowifi stop 2> /dev/null
kill $(ip netns pids epdg 2> /dev/null) $(ip netns pids ims 2> /dev/null) 2> /dev/null
ip netns del epdg 2> /dev/null
ip netns del ims 2> /dev/null
ip link del ve0 2> /dev/null
rm -rf /tmp/epdg && mkdir -p /tmp/epdg/x509 /tmp/epdg/pkcs8 /tmp/fake-modem /etc/vowifi/swanctl/x509ca
tar -xf /tmp/epdg.tar -C /tmp/epdg && rm /tmp/epdg.tar
mv /tmp/epdg/epdg.pem /tmp/epdg/x509/ && mv /tmp/epdg/epdg.key /tmp/epdg/pkcs8/
cp /tmp/epdg/milenage.uc /tmp/epdg/usim.uc /tmp/fake-modem/ && cp /tmp/epdg/ca.pem /etc/vowifi/swanctl/x509ca/lab-ca.pem
ip netns add epdg
ip link add ve0 type veth peer name ve1 netns epdg
ip addr add 198.51.100.1/24 dev ve0 && ip link set ve0 up
ip -n epdg addr add 198.51.100.2/24 dev ve1 && ip -n epdg link set ve1 up && ip -n epdg link set lo up
ip netns add ims
ip -n epdg link add vi0 type veth peer name vi1 netns ims
ip -n epdg addr add 10.46.2.1/30 dev vi0 && ip -n epdg addr add fd46:2::1/64 dev vi0 nodad && ip -n epdg link set vi0 up
ip -n ims addr add 10.46.2.2/30 dev vi1 && ip -n ims addr add fd46:2::2/64 dev vi1 nodad && ip -n ims link set vi1 up
ip -n ims link set lo up && ip -n ims addr add 10.46.1.1/32 dev lo && ip -n ims addr add fd46:1::1/128 dev lo
ip -n ims route add default via 10.46.2.1 && ip -n ims -6 route add default via fd46:2::1
ip -n epdg route add 10.46.1.1 via 10.46.2.2 && ip -n epdg -6 route add fd46:1::1 via fd46:2::2
ip -n epdg route add 10.46.0.0/24 dev ve1 && ip -n epdg -6 route add fd46::/120 dev ve1
ip netns exec epdg sysctl -qw net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1
printf '#!/bin/sh\nexec ip netns exec ims ucode -L /tmp/epdg /tmp/epdg/pcscf.uc $(cat /tmp/epdg/expires 2> /dev/null)\n' > /tmp/epdg/pcscf.sh
chmod 755 /tmp/epdg/pcscf.sh && start-stop-daemon -S -b -x /tmp/epdg/pcscf.sh
# own /var/run/vowifi (pid file, vici socket) in the mount namespace of ip netns exec
printf '#!/bin/sh\nexec ip netns exec epdg sh -c "mount -t tmpfs none /var/run/vowifi && STRONGSWAN_CONF=/tmp/epdg/strongswan.conf exec /usr/lib/vowifi/charon" > /tmp/epdg/run.log 2>&1\n' > /tmp/epdg/run.sh
chmod 755 /tmp/epdg/run.sh && mkdir -p /var/run/vowifi
start-stop-daemon -S -b -x /tmp/epdg/run.sh
uci batch << EOT
set lte-modem.modem.sms_tool=/usr/bin/fake-sms_tool
set lte-modem.modem.at_port=/tmp/fake-modem/no-tty
commit lte-modem
set vowifi.main.enabled=1
set vowifi.main.epdg=198.51.100.2
commit vowifi
EOT
EOF
epdg() { vm "/usr/lib/vowifi/swanctl $* -u unix:///tmp/epdg/charon.vici"; }
vw_wait() { # SECONDS CONDITION (eval)
	vw_end=$(($(date +%s) + $1))
	until eval "$2"; do
		[ "$(date +%s)" -lt "$vw_end" ] || return 1
		sleep 1
	done
}
vw_st() { vm "jsonfilter -i /var/run/vowifi/status.json -e '$1'" 2> /dev/null; }
vw_up() { vw_wait "$1" '[ "$(vw_st @.state)" = up ]'; }
vw_ping() { # through the tunnel from its first address of the family to the P-CSCF of that family
	vm "ping -c 1 -W 2 -I $(vw_st "@.ip[$1]") $(vw_st "@.pcscf[$1]")" > /dev/null
}
vw_inst() { vm 'ubus call service list "{\"name\":\"vowifi\"}"' | jq '.vowifi.instances // {} | length'; }
# restarts the lab P-CSCF (state and SAs gone) and vowifid (registers anew); expiry granted: $1 seconds or default
vw_ims() {
	vm "echo ${1:-} > /tmp/epdg/expires; kill \$(ip netns pids ims); : > /tmp/epdg/pcscf.log
		start-stop-daemon -S -b -x /tmp/epdg/pcscf.sh
		kill \$(ubus call service list '{\"name\":\"vowifi\"}' | jsonfilter -e '@.vowifi.instances.vowifid.pid')"
}
vw_reg() { vw_wait "$1" '[ "$(vw_st @.ims.state)" = registered ]'; }
vw_tsa() { vm 'ip xfrm state' | grep -c 'mode transport'; }
vw_ike() { vm '/usr/lib/vowifi/swanctl --list-sas --ike vowifi' | sed -n 's/^vowifi: #\([0-9]*\), ESTABLISHED.*/\1/p'; }
vw_wait 10 'epdg --stats > /dev/null 2>&1' || fail "lab ePDG not started"
epdg --load-all --file /tmp/epdg/swanctl.conf > /dev/null 2>&1

vm ': > /tmp/fake-modem/channels; /etc/init.d/vowifi start'
vw_up 40 || fail "tunnel not up: $(vm 'cat /var/run/vowifi/status.json; logread | grep -E "charon|vowifid" | tail -20')"
[ "$(vw_st '@.pcscf[*]' | tr '\n' ' ')" = '10.46.1.1 fd46:1::1 ' ] || fail "P-CSCF: $(vw_st '@.pcscf[*]')"
vw_st '@.ip[*]' | tr '\n' ' ' | grep -qE '^10\.46\.0\.[0-9]+ fd46::[0-9a-f]+ $' || fail "virtual IPs: $(vw_st '@.ip[*]')"
vm 'grep -q "matching 198.51.100.2\[ims\]" /tmp/epdg/charon.log' || fail "no APN in IDr"
[ "$(vm 'grep -c open /tmp/fake-modem/channels')" -gt 0 ] || fail "AKA not computed by the USIM"
[ "$(vm 'grep -c open /tmp/fake-modem/channels')" = "$(vm 'grep -c close /tmp/fake-modem/channels')" ] ||
	fail "USIM channel left open"
vw_ping 0 && vw_ping 1 || fail "no IPv4 and IPv6 to the P-CSCF through the tunnel"
ok "tunnel up: EAP-AKA by the USIM, APN in IDr, virtual IPv4/IPv6 and P-CSCFs, traffic through the tunnel"

vm 'ip route get 203.0.113.1' | grep -q 'dev pppoe-wan' || fail "route to the internet changed"
vm 'ip route get 10.46.1.1' | grep -q vowifi0 && fail "traffic not from the tunnel address enters the tunnel"
[ "$(vm 'ip rule; ip -6 rule' | grep -c 'lookup 118')" = 2 ] || fail "rules: $(vm 'ip rule; ip -6 rule')"
ok "only the tunnel's own addresses are routed into vowifi0"

vw_wait 20 '[ "$(vw_st @.ims.state)" = registered ]' ||
	fail "IMS not registered: $(vm 'cat /var/run/vowifi/status.json /tmp/epdg/pcscf.log; logread | grep vowifid | tail')"
vm 'grep "^registered " /tmp/epdg/pcscf.log' | grep -q ' protected fd46::' || fail "not over sec-agree and IPv6: $(vm 'cat /tmp/epdg/pcscf.log')"
[ "$(vw_st '@.ims.uris[*]' | tr '\n' ' ')" = 'sip:+15550001234@lab.invalid tel:+15550001234 ' ] ||
	fail "associated URIs: $(vw_st '@.ims.uris[*]')"
vm 'grep "^challenge " /tmp/epdg/pcscf.log' | grep -q 'hmac-sha-1-96 aes-cbc' || fail "sec-agree not AES: $(vm 'cat /tmp/epdg/pcscf.log')"
[ "$(vm 'ip xfrm state' | grep -c 'mode transport')" = 4 ] || fail "transport SAs: $(vm 'ip xfrm state')"
ok "IMS registered over IPv6 with IMS AKA by the USIM and sec-agree (four ESP SAs inside the tunnel)"

vw_ims 30
vw_wait 30 '[ "$(vw_st @.ims.expires)" = 30 ]' || fail "no registration for 30 s: $(vm 'cat /tmp/epdg/pcscf.log')"
vw_wait 30 '[ "$(vm "grep -c ^registered /tmp/epdg/pcscf.log")" -ge 2 ]' || fail "not refreshed: $(vm 'cat /tmp/epdg/pcscf.log')"
vw_reg 1 && [ "$(vw_tsa)" = 4 ] || fail "after the refresh: $(vw_st @.ims.state), $(vw_tsa) transport SAs"
ok "registration refreshed before it expires, the old SAs removed"

vm 'touch /tmp/epdg/no-sec-agree'
vw_ims
vw_wait 30 'vm "grep -q \"^registered .* plain\" /tmp/epdg/pcscf.log"' || fail "no plain registration: $(vm 'cat /tmp/epdg/pcscf.log')"
vm 'grep -q ^420 /tmp/epdg/pcscf.log' && vw_reg 1 && [ "$(vw_tsa)" = 0 ] ||
	fail "after 420: $(vw_st @.ims.state), $(vw_tsa) transport SAs, $(vm 'cat /tmp/epdg/pcscf.log')"
vm 'rm /tmp/epdg/no-sec-agree'
vw_ims
vw_wait 30 'vm "grep -q \"^registered .* protected\" /tmp/epdg/pcscf.log"' || fail "not protected again"
ok "P-CSCF without sec-agree (420): registered without it, no SAs left"

# MT: the classic GSM 7-bit example of the SMS-DELIVER, and part 1 of 2 in UCS-2 from an alphanumeric sender
vm "rm -f /etc/vowifi/inbox/*; printf '%s\n' 040B911346610089F60000208062917314080CC8F71D14969741F977FD07 \
	4407D0C2B07B0D0008622191800300231A0500032A02019A8C8BC178010020003100320033003400350036 > /tmp/epdg/mt"
vw_wait 15 '[ "$(vm "ls /etc/vowifi/inbox" | wc -l)" = 2 ]' ||
	fail "SMS not in the inbox: $(vm 'ls /etc/vowifi/inbox; cat /tmp/epdg/pcscf.log')"
in=$(vm 'cat /etc/vowifi/inbox/*.json' | jq -sc 'sort_by(.from) | map([.from, .text, .time, .smsc, .concat])')
[ "$in" = '[["+31641600986","How are you?","2002-08-26 19:37:41 -00:00","+15550000000",null],["Bank","验证码 123456","2026-12-19 08:30:00 +08:00","+15550000000",{"ref":42,"parts":2,"part":1}]]' ] ||
	fail "inbox: $in"
vw_wait 10 '[ "$(vm "grep -c \"^mt-ack .* sip:+15550000000@lab.invalid in-reply-to\" /tmp/epdg/pcscf.log")" = 2 ]' ||
	fail "no RP-ACK: $(vm 'cat /tmp/epdg/pcscf.log')"
ok "SMS received: GSM 7-bit and UCS-2 (part of a concatenated one) decoded into the inbox, RP-ACK to the SMS centre"

# results of an earlier run would end the waits below at once
vm 'rm -f /var/run/vowifi/sent/*; echo "{\"to\":\"+15550001111\",\"text\":\"Hi 你好\"}" > /var/run/vowifi/outbox/t1.json'
vw_wait 15 'vm "[ -e /var/run/vowifi/sent/t1.json ]"' ||
	fail "no result for the SMS: $(vm 'cat /tmp/epdg/pcscf.log; logread | grep vowifid | tail -5')"
[ "$(vm 'jsonfilter -i /var/run/vowifi/sent/t1.json -e @.state')" = sent ] || fail "SMS: $(vm 'cat /var/run/vowifi/sent/t1.json')"
vm 'grep -qx "mo +15550001111 +15550000000 sip:+15550000000@ims.mnc001.mcc001.3gppnetwork.org;user=phone Hi 你好" /tmp/epdg/pcscf.log' ||
	fail "SMS at the SMS centre: $(vm 'grep ^mo /tmp/epdg/pcscf.log')"
vm 'touch /tmp/epdg/rp-error; echo "{\"to\":\"+15550001111\",\"text\":\"x\"}" > /var/run/vowifi/outbox/t2.json'
vw_wait 15 'vm "[ -e /var/run/vowifi/sent/t2.json ]"' || fail "no result for the refused SMS"
vm 'rm /tmp/epdg/rp-error'
[ "$(vm 'jsonfilter -i /var/run/vowifi/sent/t2.json -e @.error')" = 'RP-ERROR cause 41' ] ||
	fail "refused SMS: $(vm 'cat /var/run/vowifi/sent/t2.json')"
ok "SMS sent to the SMS centre of the SIM: RP-ACK ends it as sent, RP-ERROR as failed"

vm 'fw4 -q reload; /etc/init.d/vowifi start'
[ "$(vm 'nft list chain inet fw4 input' | grep -c '"vowifi0"')" = 2 ] || fail "firewall: $(vm 'nft list chain inet fw4 input')"
ok "firewall: ESP and the SIP ports open on vowifi0 only, from the fw4 include after a reload and not twice"

# luci-app-lte-modem with vowifi: status, SMS list, delete and send, the switch, the bot
st=$(lm_ubus status '{}')
echo "$st" | jq -e '.vowifi | .installed and .enabled and .state == "up" and .ims.state == "registered" and
	.ims.uris == ["sip:+15550001234@lab.invalid", "tel:+15550001234"]' > /dev/null || fail "status: $(echo "$st" | jq -c .vowifi)"
# A restarted bot drops what queued up meanwhile: one start, and asked only after it (a new setMyCommands).
lm_n=$(cat "$TG/calls" 2> /dev/null | grep -c '^setMyCommands ' || true)
vm 'rm -f /etc/lte-modem.pushed; uci set lte-modem.telegram.enabled=1; uci commit lte-modem; /etc/init.d/lte-modem restart'
lm_wait 30 '[ "$(cat "$TG/calls" 2> /dev/null | grep -c "^setMyCommands ")" -gt "$lm_n" ]' &&
	lm_wait 30 'vm "[ -s /etc/lte-modem.pushed ]"' || fail "bot: not started ($(cat "$TG/stub.log"))"
# part 2 of 2 of the UCS-2 message, a second later
vm "printf '%s\n' 4407D0C2B07B0D0008622191800310230C0500032A02020020006F006B > /tmp/epdg/mt"
lm_wait 40 'lm_sent 42 | grep -q "验证码 123456 ok"' || fail "bot: SMS over VoWiFi not pushed: $(lm_sent 42)"
lm_sent 42 | grep -qE '^"SMS 2026-12-19 00:30:00 from Bank \[IMS:[0-9-]+,IMS:[0-9-]+\]\\n' || fail "bot: push: $(lm_sent 42)"
l=$(lm_ubus sms_list '{}' | jq -c '[.messages[] | select(.id | startswith("IMS:")) | [.sender, .text, .timestamp, .complete]]')
[ "$l" = '[["Bank","验证码 123456 ok","2026-12-19 00:30:00",true],["+31641600986","How are you?","2002-08-26 19:37:41",true]]' ] ||
	fail "sms_list: $l"
id=$(lm_ubus sms_list '{}' | jq -r '.messages[] | select(.sender == "+31641600986") | .id')
lm_ubus sms_delete "{\"id\":\"$id\"}" | jq -e .ok > /dev/null || fail "sms_delete $id"
[ "$(vm 'ls /etc/vowifi/inbox' | wc -l)" = 2 ] || fail "sms_delete: $(vm 'ls /etc/vowifi/inbox')"
lm_ubus sms_delete '{"id":"IMS:1-1"}' | jq -e '.error == "IMS:1-1: no such message"' > /dev/null || fail "sms_delete of a missing one"
ok "lte-modem: VoWiFi state, SMS over VoWiFi listed with local times, joined, pushed by the bot and deleted"

lm_reply 42 /vowifi '^"VoWiFi: tunnel up \(ePDG 198\.51\.100\.2\), IMS registered as sip:\+15550001234@lab\.invalid, tel:\+15550001234"$'
lm_reply 42 /status 'Default route.*VoWiFi: tunnel up'
lm_reply 42 '/send +15550001111 hello' 'Sent to \+15550001111 \(1 part\(s\), over VoWiFi\)'
vm 'grep -q "^mo +15550001111 .* hello$" /tmp/epdg/pcscf.log' || fail "/send: not at the SMS centre"
lm_ubus set_vowifi '{"enabled":false}' | jq -e '.enabled == false and .state == "off"' > /dev/null || fail "set_vowifi off"
vw_wait 10 '[ "$(vw_inst)" = 0 ]' || fail "set_vowifi: still running"
lm_reply 42 /vowifi '^"VoWiFi: off"$'
lm_reply 42 '/vowifi on' '^"VoWiFi: tunnel '
vw_up 40 && vw_reg 20 || fail "/vowifi on: not registered again"
lm_reply 42 '/vowifi maybe' 'Usage: /vowifi'
vm 'uci set lte-modem.telegram.enabled=0; uci commit lte-modem; /etc/init.d/lte-modem restart'
ok "bot and LuCI: /vowifi, its state in /status, /send over VoWiFi, the switch through ubus and the bot"

vm 'kill -9 $(for p in $(pidof charon); do grep -q epdg /proc/$p/environ || echo $p; done)'
vw_wait 15 '[ "$(vw_st @.state)" != up ]' || fail "killed charon still reported up"
vw_up 60 && vw_ping 0 || fail "not back after charon was killed: $(vm 'cat /var/run/vowifi/status.json')"
vw_reg 20 && [ "$(vw_tsa)" = 4 ] || fail "IMS not registered again: $(vw_st @.ims.state), $(vw_tsa) transport SAs"
ok "back up and registered again after charon was killed (procd respawn, connection loaded again)"

n=$(vw_ike)
epdg --terminate --ike epdg > /dev/null
vw_wait 20 '[ -n "$(vw_ike)" ] && [ "$(vw_ike)" != "$n" ]' && vw_up 10 && vw_ping 0 ||
	fail "no new IKE_SA after the ePDG closed it"
ok "new IKE_SA after the ePDG closed the old one"

vm 'mv /tmp/fake-modem/usim.uc /tmp/fake-modem/usim.off'
epdg --terminate --ike epdg > /dev/null
vw_wait 20 '[ "$(vw_st @.state)" = connecting ]' || fail "up without the USIM"
sleep 10
[ "$(vw_st @.state)" = connecting ] || fail "up without the USIM"
vm 'mv /tmp/fake-modem/usim.off /tmp/fake-modem/usim.uc'
vw_up 150 && vw_ping 0 || fail "not retried once the USIM answers again"
ok "AKA failure: connecting, retried every two minutes"

vm 'uci set vowifi.main.enabled=0; uci commit vowifi; /etc/init.d/vowifi reload'
vw_wait 10 '[ "$(vw_inst)" = 0 ]' || fail "still running when disabled"
vm 'ip link show vowifi0' > /dev/null 2>&1 && fail "vowifi0 left when disabled"
[ "$(vm 'ip rule; ip -6 rule' | grep -c 'lookup 118')" = 0 ] || fail "rules left when disabled"
vm '[ ! -e /var/run/vowifi/status.json ]' || fail "status left when disabled"
[ "$(vw_tsa)" = 0 ] && [ "$(vm 'ip xfrm policy' | grep -c 'mode transport')" = 0 ] || fail "sec-agree SAs left when disabled"
vm 'uci set vowifi.main.enabled=1; uci commit vowifi; /etc/init.d/vowifi reload'
vw_up 40 && vw_ping 0 || fail "not up when enabled again"
vw_reg 20 || fail "IMS not registered when enabled again"
ok "switch: off removes the tunnel, interface, rules and SAs; on brings it back"

vm sh -s << 'EOF'
uci set vowifi.main.enabled=0; uci commit vowifi; /etc/init.d/vowifi reload
rm -f /etc/vowifi/inbox/*
kill $(ip netns pids epdg) $(ip netns pids ims) 2> /dev/null; ip netns del epdg; ip netns del ims; ip link del ve0 2> /dev/null
true
EOF
