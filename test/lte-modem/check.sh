# luci-app-lte-modem assertions, sourced by `test/lab.sh check` (vm, ok, fail, D and TOP come from lab.sh).
# The lab has no modem: fake uqmi and sms_tool scripts, and a Telegram API stub at 203.0.113.1:8081 in the
# "internet" namespace, reached through PPPoE like the real API.
LM=$TOP/test/lte-modem
TG=$D/tg
rm -rf "$TG"
mkdir -p "$TG"
ip netns exec fcl-wan python3 -I "$LM/telegram_stub.py" 203.0.113.1 8081 "$TG" > "$TG/stub.log" 2>&1 &
LM_STUB=$!
trap 'kill $LM_STUB 2>/dev/null' EXIT

# lm_wait SECONDS CONDITION: true once CONDITION (eval) holds
lm_wait() {
	lm_end=$(($(date +%s) + $1))
	until eval "$2"; do
		[ "$(date +%s)" -lt "$lm_end" ] || return 1
		sleep 1
	done
}

# lm_sent CHAT: what the bot sent to CHAT, one JSON string per message
lm_sent() {
	sed -n 's/^sendMessage //p' "$TG/calls" 2> /dev/null | jq -c --arg c "$1" 'select(.chat_id == $c) | .text'
}

lm_ask() { # CHAT TEXT
	jq -nc --arg c "$1" --arg t "$2" '{chat: {id: ($c | tonumber)}, text: $t}' > "$TG/updates.new"
	mv "$TG/updates.new" "$TG/updates"
}

lm_reply() { # CHAT TEXT PATTERN: the answer to TEXT matches PATTERN (grep -E)
	lm_chat=$1
	lm_n=$(lm_sent "$1" | wc -l)
	lm_ask "$1" "$2"
	lm_wait 30 '[ "$(lm_sent "$lm_chat" | wc -l)" -gt "$lm_n" ]' || fail "$2: no answer"
	lm_sent "$1" | tail -n 1 | grep -qE "$3" || fail "$2: unexpected answer $(lm_sent "$1" | tail -n 1)"
}

lm_msg() { # STORAGE INDEX JSON: a message in the fake modem, JSON without its leading {"index":N,
	echo "$3" | vm "mkdir -p /tmp/fake-modem/$1 && cat > /tmp/fake-modem/$1/$2"
}

# lm_apply: the event LuCI sends after saving lte-modem (reload_config only fires when the file differs from its last run)
lm_apply() {
	vm 'uci commit lte-modem && ubus call service event "{\"type\":\"config.change\",\"data\":{\"package\":\"lte-modem\"}}"'
}

lm_ubus() { # METHOD JSON
	vm "ubus call lte-modem $1 '$2'"
}

lm_wait 10 'ip netns exec fcl-wan ss -ltnH | grep -q 203.0.113.1:8081' || fail "Telegram stub not listening ($(cat "$TG/stub.log"))"
vm 'cat > /usr/bin/fake-uqmi && chmod 755 /usr/bin/fake-uqmi' < "$LM/fake-uqmi"
vm 'cat > /usr/bin/fake-sms_tool && chmod 755 /usr/bin/fake-sms_tool' < "$LM/fake-sms_tool"
vm '/etc/init.d/lte-modem stop 2> /dev/null; rm -rf /tmp/fake-modem /tmp/lte-modem /etc/lte-modem.pushed'
lm_msg ME 0 '"sender":"12345","timestamp":"2026-12-18 15:57:21","content":"old"}'
lm_msg ME 1 '"sender":"10086","timestamp":"2026-12-19 08:00:00","reference":7,"part":2,"total":2,"content":"world"}'
lm_msg ME 2 '"sender":"10086","timestamp":"2026-12-19 08:00:00","reference":7,"part":1,"total":2,"content":"hello "}'
lm_msg SM 0 '"sender":"+8613800000000","timestamp":"2026-12-19 09:00:00","content":"\u4f60\u597d"}'
vm 'uci -q delete lte-modem.telegram.chat_id; uci batch' << 'EOF'
set lte-modem.modem.uqmi=/usr/bin/fake-uqmi
set lte-modem.modem.sms_tool=/usr/bin/fake-sms_tool
set lte-modem.modem.at_port=/tmp/fake-modem/no-tty
set lte-modem.telegram.api=http://203.0.113.1:8081
set lte-modem.modem.ip_url=http://203.0.113.1:8081/ip
set lte-modem.telegram.token=123:abc
add_list lte-modem.telegram.chat_id=42
set lte-modem.telegram.sms_interval=10
set lte-modem.telegram.enabled=0
commit lte-modem
EOF
# Registers the reload trigger, as at boot; no bot while disabled.
vm '/etc/init.d/lte-modem start'

st=$(lm_ubus status '{}')
echo "$st" | jq -e '.mode == "online" and .band == "LTE BAND 3" and .access == "FDD LTE" and .channel == 1825 and
	.signal.rsrp == -97 and .serving.plmn_description == "Test" and .interface.name == "wwan" and .interface.up == false and
	has("default_route")' > /dev/null || fail "status: $st"
ok "status: mode, signal, operator, band, interface"

l=$(lm_ubus sms_list '{}')
echo "$l" | jq -e '[.messages[] | [.id, .sender, .text, .complete]] == [["SM:0", "+8613800000000", "你好", true],
	["ME:2,ME:1", "10086", "hello world", true], ["ME:0", "12345", "old", true]]' > /dev/null || fail "sms_list: $l"
ok "sms_list: storages merged, newest first, parts joined in order, UCS-2 text"

lm_ubus sms_delete '{"id":"XX:1"}' | jq -e .error > /dev/null || fail "sms_delete: invalid id accepted"
lm_ubus sms_delete '{"id":"SM:7"}' | jq -e '.error | test("CMS ERROR")' > /dev/null || fail "sms_delete: no error for a missing message"
lm_ubus at '{"command":"reboot"}' | jq -e .error > /dev/null || fail "at: a command without AT accepted"
lm_ubus at '{"command":"AT+CSQ"}' | jq -e '.output | test("OK")' > /dev/null || fail "at: no answer passed through"
ok "sms_delete and at: input checked, AT answer passed through"

lm_ubus set_mode '{"airplane":true}' | jq -e '.mode == "low_power"' > /dev/null || fail "set_mode: airplane on"
lm_ubus set_mode '{"airplane":false}' | jq -e '.mode == "online"' > /dev/null || fail "set_mode: airplane off"
ok "set_mode: low_power and back online"

lm_ubus sms_send '{"number":"10086","text":"hi"}' | jq -e '.error | test("cannot set up")' > /dev/null ||
	fail "sms_send: no error without an AT port"
lm_ubus sms_send '{"number":"10086; reboot","text":"hi"}' | jq -e '.error == "invalid number"' > /dev/null ||
	fail "sms_send: invalid number accepted"
ok "sms_send: number checked, error without an AT port"

# pdus.json was written out field by field from 3GPP TS 23.040 (SMS-SUBMIT, UCS-2, 8-bit concatenation
# reference 7): one part, two parts, a split that must not cut the surrogate pair of an emoji, an empty text.
p=$(vm 'cat > /tmp/pdu-test.uc && ucode /tmp/pdu-test.uc' << 'EOF'
import * as lm from 'lte-modem';
let a = '';
for (let i = 0; i < 66; i++)
	a += 'a';
print(sprintf('%J\n', [ lm.sms_pdus('10086', '你好', 7), lm.sms_pdus('+8613800000000', a + 'aaaaa', 7),
	lm.sms_pdus('10086', a + '😀bbbbbbbbbb', 7), lm.sms_pdus('10086', '', 7) ]));
EOF
)
echo "$p" | jq -e --slurpfile e "$LM/pdus.json" '. == $e[0]' > /dev/null || fail "sms_pdus: $p"
ok "sms_pdus: UCS-2 PDUs, concatenation, surrogate pairs kept whole"

# The stub answers the address it sees, which is the PPPoE address: no NAT between the lab router and its internet.
p=$(vm "ucode -e 'import * as lm from \"lte-modem\"; print(sprintf(\"%J\", lm.public_ip()));'")
echo "$p" | jq -e '.default_route != null and (.uplinks | length) == 2 and .uplinks[0].interface == "wan" and
	.uplinks[0].up and .uplinks[0].ipv4 != null and .uplinks[0].ipv4 == .uplinks[0].address and
	.uplinks[1].interface == "wwan" and .uplinks[1].up == false' > /dev/null || fail "public_ip: $p"
ok "public_ip: IPv4 asked through each uplink, LTE down"

vm 'uci set lte-modem.telegram.enabled=1'
lm_apply
lm_wait 20 'grep -q "^setMyCommands " "$TG/calls" 2> /dev/null' || fail "bot: not started ($(cat "$TG/stub.log"))"
lm_wait 20 'vm "[ -s /etc/lte-modem.pushed ]"' || fail "bot: messages there at the first start not recorded"
[ -z "$(lm_sent 42)" ] || fail "bot: pushed messages that were there at the first start"
ok "bot: started by the config.change trigger, old messages not pushed"

lm_msg ME 3 '"sender":"95588","timestamp":"2026-12-19 10:00:00","content":"code 123456"}'
lm_wait 30 'lm_sent 42 | grep -q "code 123456"' || fail "bot: new SMS not pushed"
lm_sent 42 | grep -qF '"SMS 2026-12-19 10:00:00 from 95588 [ME:3]\ncode 123456"' || fail "bot: push format: $(lm_sent 42)"
ok "bot: new SMS pushed to the allowed chat"

lm_msg ME 4 '"sender":"10010","timestamp":"2026-12-19 11:00:00","reference":9,"part":1,"total":2,"content":"part one, "}'
sleep 15
if lm_sent 42 | grep -q "part one"; then fail "bot: pushed an incomplete multipart message"; fi
lm_msg ME 5 '"sender":"10010","timestamp":"2026-12-19 11:00:01","reference":9,"part":2,"total":2,"content":"part two"}'
lm_wait 30 'lm_sent 42 | grep -q "part one, part two"' || fail "bot: joined multipart message not pushed"
ok "bot: multipart message pushed once complete"

lm_reply 42 /status 'Mode: online.*Band: LTE BAND 3.*Default route'
lm_reply 42 '/sms 2' 'part one, part two.*code 123456'
lm_reply 42 '/read ME:3' 'code 123456'
lm_reply 42 '/send 10086 你好' 'Not sent: cannot set up'
lm_reply 42 '/airplane on' 'Mode: low_power'
lm_reply 42 '/airplane off' 'Mode: online'
lm_reply 42 '/del ME:3' 'Deleted ME:3'
vm 'grep -qx ME:3 /tmp/fake-modem/deleted' || fail "/del: message not deleted"
lm_reply 42 /ip 'wan.*IPv4: [0-9.]+.*IPv6: .*IPv6 prefix: .*wwan: down'
lm_reply 42 /help 'airplane on.off'
ok "bot: /status /sms /read /send /airplane /del /ip /help"

lm_ask 99 /status
sleep 6
[ -z "$(lm_sent 99)" ] || fail "bot: answered chat 99"
vm 'logread -e lte-modem' | grep -q 'ignoring chat 99' || fail "bot: chat 99 not logged"
ok "bot: other chats ignored"

# A restarted bot drops what queued up meanwhile: ask only after its new start (a new setMyCommands).
lm_n=$(grep -c '^setMyCommands ' "$TG/calls")
vm 'uci add_list lte-modem.telegram.chat_id=99'
lm_apply
lm_wait 20 '[ "$(grep -c "^setMyCommands " "$TG/calls")" -gt "$lm_n" ]' || fail "bot: not restarted after a settings change"
sleep 2
lm_reply 99 /status 'Mode: online'
ok "bot: a chat ID added while running takes effect"

vm 'ifdown wan'
sleep 5
vm 'ifup wan'
lm_wait 60 'vm "ifstatus wan | jsonfilter -e @.up" | grep -q true' || fail "wan did not come back"
# After the re-dial netifd still lists the static route to 203.0.113.0/24, but the kernel lost it (lab only).
vm 'ip route replace 203.0.113.0/24 dev pppoe-wan'
lm_wait 90 'lm_sent 42 | grep -q " wan up, default route now"' || fail "bot: no wan up notice"
[ "$(lm_sent 42 | grep -c " wan down, default route now")" = 1 ] || fail "bot: not exactly one wan down notice: $(lm_sent 42)"
lm_down=$(lm_sent 42 | grep -n " wan down, default route now" | cut -d: -f1)
lm_up=$(lm_sent 42 | grep -n " wan up, default route now" | cut -d: -f1)
[ "$lm_down" -lt "$lm_up" ] || fail "bot: wan up notice before the down notice"
lm_tz=$(vm 'date +%Z')
lm_sent 42 | grep -q "[0-9] $lm_tz wan up, default route now" || fail "bot: no time zone in the notice: $(lm_sent 42)"
ok "bot: one wan down and one wan up notice, in order, with the time zone, sent once the WAN was back"

lm_k=$(vm 'logread' | grep -c 'lte-modem::bot .* not stopped on SIGTERM')
vm 'uci set lte-modem.telegram.token='
lm_apply
lm_wait 15 '! vm "ps w" | grep -q "[b]ot.uc"' || fail "bot: still running without a token"
vm 'logread -e lte-modem' | grep -q 'without a bot token' || fail "bot: no log line for the missing token"
[ "$(vm 'logread' | grep -c 'lte-modem::bot .* not stopped on SIGTERM')" = "$lm_k" ] || fail "bot: needed SIGKILL to stop"
ok "bot: stopped by SIGTERM; not started without a token"

vm 'uci set lte-modem.telegram.enabled=0'
lm_apply
kill $LM_STUB 2> /dev/null || true
