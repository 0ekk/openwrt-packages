#!/bin/sh
# Copyright (C) 2023-2026 muink https://github.com/muink
#
# natmap runs this with SECTIONID in the environment whenever a mapping changes:
# ip port ip4p inner_port protocol inner_ip
export ip="$1" port="$2" ip4p="$3" inner_port="$4" protocol="$5" inner_ip="$6"
shift 6

. /lib/functions.sh
. /usr/share/libubox/jshn.sh

INITD=/etc/init.d/natmap
STATUS_PATH=/var/run/natmap
STATUS="$STATUS_PATH/$PPID.json"

log() {
	logger -t natmap -p daemon.warn "section $SECTIONID: $*"
}

opt() {
	config_get "$1" "$SECTIONID" "$1" "$2"
}

# replace <var> <from> <to>: literal replacement, the values never reach a sed script.
replace() {
	local in out=
	eval "in=\$$1"
	while :; do
		case "$in" in *"$2"*) ;; *) break;; esac
		out="$out${in%%"$2"*}$3"
		in=${in#*"$2"}
	done
	eval "$1=\$out\$in"
}

# Tokens reach the scripts as a list of quoted assignments that is safe to eval.
add_token() {
	local key="${1%%=*}" val="${1#*=}"
	case "$key" in
	"$1"|''|[0-9]*|*[!A-Za-z0-9_]*|PATH|IFS|ENV|LD_*|BASH*|PS[0-9]|CURL*)
		log "ignoring the token '$key'"
		return 0;;
	esac
	case "$val" in \"*\"|\'*\') val=${val#?}; val=${val%?};; esac
	replace val "'" "'\\''"
	tokens="$tokens $key='$val'"
}

# Still the current mapping? A retry must not overwrite what a newer mapping has published.
current() {
	local now=
	[ -f "$STATUS" ] && read -r now < "$STATUS"
	[ "$now" = "$status" ]
}

do_refresh() {
	local clt_script clt_scheme clt_web_port clt_username clt_password forward_target
	opt clt_script; opt clt_scheme http; opt clt_web_port; opt clt_username; opt clt_password; opt forward_target
	json_init
	json_add_string scheme "$clt_scheme"
	json_add_int web_port "$clt_web_port"
	json_add_string username "$clt_username"
	json_add_string password "$clt_password"
	json_add_string host "$forward_target"
	json_add_int port "$port"
	"$clt_script" "$(json_dump)"
}

do_notify() {
	local notify_script notify_custom_domain notify_text tokens= text
	opt notify_script; opt notify_custom_domain; opt notify_text
	config_list_foreach "$SECTIONID" notify_tokens add_token
	text=${notify_text:-"NATMap: ${comment:+<comment>: }[<PROTOCOL>] <inner_ip>:<inner_port> -> <ip>:<port>"}
	replace text '<protocol>' "$protocol"
	replace text '<PROTOCOL>' "$(echo "$protocol" | tr a-z A-Z)"
	replace text '<inner_ip>' "$inner_ip"
	replace text '<inner_port>' "$inner_port"
	replace text '<ip>' "$ip"
	replace text '<port>' "$port"
	replace text '<comment>' "$comment"
	json_init
	json_add_string custom_domain "$notify_custom_domain"
	json_add_string text "$text"
	json_add_string tokens "$tokens"
	json_add_string comment "$comment"
	"$notify_script" "$(json_dump)"
}

do_ddns() {
	local ddns_script ddns_a ddns_aaaa ddns_txt ddns_txt_content ddns_srv ddns_srv_serv ddns_srv_proto
	local ddns_srv_target ddns_srv_priority ddns_srv_weight family tokens=
	local ddns_https ddns_https_target ddns_https_svcparams ddns_https_priority
	opt ddns_script; opt ddns_a; opt ddns_aaaa; opt family ipv4; opt ddns_txt; opt ddns_txt_content
	opt ddns_srv; opt ddns_srv_serv; opt ddns_srv_proto tcp; opt ddns_srv_target "$ddns_srv"
	opt ddns_srv_priority 0; opt ddns_srv_weight 65535
	opt ddns_https; opt ddns_https_target .; opt ddns_https_svcparams 'alpn="h2,http/1.1"'; opt ddns_https_priority 1
	config_list_foreach "$SECTIONID" ddns_tokens add_token

	replace ddns_txt_content '{{port}}' "$port"
	replace ddns_txt_content '{{ip}}' "$ip"
	# $ip and $port come from natmap and are plain addresses and numbers.
	case "$ddns_https_svcparams" in
	*port=*) ddns_https_svcparams=$(echo "$ddns_https_svcparams" | sed -E "s,\bport=[0-9]*,port=$port,");;
	*) ddns_https_svcparams="$ddns_https_svcparams port=$port";;
	esac
	case "$family" in
	ipv4) ddns_https_svcparams=$(echo "$ddns_https_svcparams" | sed -E "s|\b(ipv4hint=)\S*|\1$ip|");;
	ipv6) ddns_https_svcparams=$(echo "$ddns_https_svcparams" | sed -E "s|\b(ipv6hint=)\S*|\1$ip|");;
	esac

	json_init
	json_add_string tokens "$tokens"
	json_add_string ip "$ip"
	json_add_int port "$port"
	if [ "$family" = ipv6 ]; then
		json_add_string hostype AAAA
		json_add_string host "$ddns_aaaa"
	else
		json_add_string hostype A
		json_add_string host "$ddns_a"
	fi
	[ -n "$ddns_txt" ] && {
		json_add_string txt "$ddns_txt"
		json_add_string txt_content "$ddns_txt_content"
	}
	[ -n "$ddns_srv" ] && {
		json_add_string srv "$ddns_srv"
		json_add_string srv_serv "$ddns_srv_serv"
		json_add_string srv_proto "$ddns_srv_proto"
		json_add_string srv_target "$ddns_srv_target"
		json_add_int srv_priority "$ddns_srv_priority"
		json_add_int srv_weight "$ddns_srv_weight"
	}
	[ -n "$ddns_https" ] && {
		json_add_string https "$ddns_https"
		json_add_string https_target "$ddns_https_target"
		json_add_string https_svcparams "$ddns_https_svcparams"
		json_add_int https_priority "$ddns_https_priority"
	}
	"$ddns_script" "$(json_dump)"
}

# Run every action once, then retry the failed ones together: one waiting shell at most.
run_actions() {
	local pending="$1" failed a delay out
	for delay in 0 15 60 300 600; do
		sleep "$delay"
		current || return 0
		failed=
		for a in $pending; do
			out=$("do_$a" 2>&1) || {
				failed="$failed $a"
				log "$a failed: $(echo "$out" | tail -n 1 | cut -c1-200)"
			}
		done
		[ -n "$failed" ] || return 0
		pending=$failed
	done
	log "gave up on:$pending ($ip:$port)"
}

config_load natmap
opt comment; opt forward 0; opt forward_mode via; opt forward_port; opt refresh 0
opt notify_enable 0; opt ddns_enable 0; opt custom_script

json_init
json_add_string sid "$SECTIONID"
json_add_string comment "$comment"
json_add_string ip "$ip"
json_add_int port "$port"
json_add_string ip4p "$ip4p"
json_add_int inner_port "$inner_port"
json_add_string protocol "$protocol"
json_add_string inner_ip "$inner_ip"
status=$(json_dump)
for f in "$STATUS_PATH"/*.json; do
	[ -f "$f" ] && [ "$f" != "$STATUS" ] && [ "$(jsonfilter -q -i "$f" -e '@.sid')" = "$SECTIONID" ] && rm -f "$f"
done
echo "$status" > "$STATUS.tmp" && mv "$STATUS.tmp" "$STATUS"

# Forward port 0 follows the public port: refresh the firewall rule, natmap itself keeps running.
[ "$forward" = 1 ] && [ "$forward_mode" = dnat ] && [ "$forward_port" = 0 ] && "$INITD" start "$SECTIONID"

ubus -t 1 send natmap.update "$status"

pending=
[ "$forward" = 1 ] && [ "$refresh" = 1 ] && pending="$pending refresh"
[ "$notify_enable" = 1 ] && pending="$pending notify"
[ "$ddns_enable" = 1 ] && pending="$pending ddns"
if [ -n "$pending" ]; then
	run_actions "$pending" </dev/null >/dev/null 2>&1 &
fi

[ -n "$custom_script" ] && exec "$custom_script" "$ip" "$port" "$ip4p" "$inner_port" "$protocol" "$inner_ip" "$SECTIONID" "$comment" "$@"
exit 0
