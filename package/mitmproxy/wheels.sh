#!/bin/sh
# Writes wheels.list, the pinned Python wheels of package/mitmproxy, for a mitmproxy release:
#   package/mitmproxy/wheels.sh 12.3.2
# Needs uv, curl and jq. Then set PKG_VERSION, and RS_VERSION with its hash, in the Makefile to match:
# the script prints the mitmproxy_rs release that was resolved.
set -eu
cd "$(dirname "$0")"
PY=3.13

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
echo "mitmproxy==$1" > "$t/in"
# Built from source, and not needed (see files/lib/mitmproxy_linux).
printf 'mitmproxy-rs; sys_platform == "never"\nmitmproxy-linux; sys_platform == "never"\n' > "$t/override"
uv pip compile -q --no-header --no-annotate --python-version $PY --python-platform x86_64-unknown-linux-musl \
	--only-binary :all: --override "$t/override" "$t/in" | sed 's/ *;.*//' > "$t/pins"

{
	echo "# <sha256> <url>, written by wheels.sh for mitmproxy $1, Python $PY, x86_64 musl"
	while IFS== read -r name _ version; do
		curl -fsS "https://pypi.org/pypi/$name/$version/json" | jq -er --arg py "cp$(echo $PY | tr -d .)" '
			[.urls[] | select(.packagetype == "bdist_wheel") | .filename as $f
				| (if $f | test("-" + $py + "-" + $py + "-musllinux_[0-9_]+x86_64") then 0
					elif $f | test("-cp3[0-9]+-abi3-musllinux_[0-9_]+x86_64") then 1
					elif $f | test("-(py2\\.)?py3-none-any\\.whl$") then 2 else empty end) as $rank
				| { rank: $rank, f: $f, line: (.digests.sha256 + " " + .url) }]
			# Of several stable ABI wheels take the newest ABI.
			| sort_by(.rank, (.f | capture("-cp3(?<n>[0-9]+)-abi3").n // "0" | -tonumber)) | .[0].line' ||
			{ echo "no wheel for $name $version" >&2; exit 1; }
	done < "$t/pins"
} > "$t/list"
mv "$t/list" wheels.list
chmod 644 wheels.list
curl -fsS "https://pypi.org/pypi/mitmproxy/$1/json" | jq -r '.info.requires_dist[] | select(startswith("mitmproxy-rs"))' >&2
