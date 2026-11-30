#!/bin/sh
# Copyright (C) 2023-2026 muink https://github.com/muink
#
# depends curl jsonfilter

CURL="$(command -v natmap-curl)"
# Fail on HTTP errors, so that update.sh sees them and retries.
CURL_OPTS="-fsSL --connect-timeout 5 --max-time 30 --retry 2"

. /usr/share/libubox/jshn.sh

# JSON_EXPORT <json>
JSON_EXPORT() {
	for k in $ALL_PARAMS; do
		jsonfilter -qs "$1" -e "$k=@['$k']"
	done
}

# INIT_GLOBAL_VAR <var1> [var2] [var3] ...
INIT_GLOBAL_VAR() {
	for _key in "$@"; do
		eval "$_key=''"
	done
}

# POST_JSON <url> [curl options]: POST the jshn object being built
POST_JSON() {
	local url="$1"
	shift
	$CURL $CURL_OPTS -o /dev/null -X POST -H 'Content-Type: application/json' "$@" -d "$(json_dump)" --url "$url"
}
