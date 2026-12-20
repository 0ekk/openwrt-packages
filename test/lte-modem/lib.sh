# Shared by the lte-modem and vowifi checks: a Telegram API stub at 203.0.113.1:8081 in the "internet" namespace,
# reached through PPPoE like the real API, the bot settings for it (bot off, chat 42), and helpers.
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

# lm_apply: the event LuCI sends after saving lte-modem (reload_config only fires when the file differs from its last run)
lm_apply() {
	vm 'uci commit lte-modem && ubus call service event "{\"type\":\"config.change\",\"data\":{\"package\":\"lte-modem\"}}"'
}

lm_ubus() { # METHOD JSON
	vm "ubus call lte-modem $1 '$2'"
}

lm_wait 10 'ip netns exec fcl-wan ss -ltnH | grep -q 203.0.113.1:8081' || fail "Telegram stub not listening ($(cat "$TG/stub.log"))"
vm 'uci -q delete lte-modem.telegram.chat_id; uci batch' << 'EOF'
set lte-modem.telegram.api=http://203.0.113.1:8081
set lte-modem.modem.ip_url=http://203.0.113.1:8081/ip
set lte-modem.telegram.token=123:abc
add_list lte-modem.telegram.chat_id=42
set lte-modem.telegram.sms_interval=10
set lte-modem.telegram.enabled=0
commit lte-modem
EOF
