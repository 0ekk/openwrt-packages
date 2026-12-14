#!/bin/sh
# Moves package/kubernetes to the newest patch release of its minor version, or of the one given.
# The source archive must carry the signature of the Kubernetes release process. crictl has no
# signed releases, so it only moves when a minor version is given, that is by hand.
# Usage, from the repository root (needs curl, jq, git and cosign):
#   .github/kubernetes-update.sh [<minor version>]   e.g. 1.38; default: the packaged one
# Prints the versions of the package; prints nothing and changes nothing when nothing is new.
set -eu
mk=package/kubernetes/Makefile
old=$(sed -n 's/^PKG_VERSION:=//p' $mk)
oldcri=$(sed -n 's/^CRICTL_VERSION:=//p' $mk)
minor=${1:-${old%.*}}
echo "$minor" | grep -qxE '1\.[0-9]+' || { echo "not a minor version: $minor" >&2; exit 1; }

new=$(curl -fsSL --retry 3 "https://dl.k8s.io/release/stable-$minor.txt")
new=${new#v}
echo "$new" | grep -qxE "1\.${minor#1.}\.[0-9]+" || { echo "unexpected version: $new" >&2; exit 1; }
[ "$(printf '%s\n' "$old" "$new" | sort -V | tail -n 1)" = "$new" ] || { echo "$new is older than $old" >&2; exit 1; }
cri=$oldcri
if [ $# -gt 0 ]; then
	cri=$(git ls-remote --tags --refs https://github.com/kubernetes-sigs/cri-tools "v$minor.*" |
		sed 's#.*refs/tags/v##' | grep -xE '[0-9.]+' | sort -V | tail -n 1)
	[ -n "$cri" ] || { echo "cri-tools has no release for $minor yet" >&2; exit 1; }
fi
[ "$new $cri" != "$old $oldcri" ] || exit 0

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
set --
if [ "$new" != "$old" ]; then
	for f in src.tar.gz src.tar.gz.sig src.tar.gz.cert; do
		curl -fsSL --retry 3 -o "$d/$f" "https://dl.k8s.io/v$new/kubernetes-$f"
	done
	cosign verify-blob "$d/src.tar.gz" --signature "$d/src.tar.gz.sig" --certificate "$d/src.tar.gz.cert" \
		--certificate-identity krel-staging@k8s-releng-prod.iam.gserviceaccount.com \
		--certificate-oidc-issuer https://accounts.google.com >&2
	hash=$(sha256sum "$d/src.tar.gz" | cut -d' ' -f1)

	# The Go release that Kubernetes built this version with.
	go=$(tar -xzOf "$d/src.tar.gz" .go-version)
	gohash=$(curl -fsSL --retry 3 'https://go.dev/dl/?mode=json&include=all' |
		jq -r --arg f "go$go.linux-amd64.tar.gz" '.[].files[] | select(.filename == $f).sha256')
	echo "$gohash" | grep -qxE '[0-9a-f]{64}' || { echo "no hash for Go $go" >&2; exit 1; }
	set -- -e "s/^PKG_VERSION:=.*/PKG_VERSION:=$new/" -e "s/^PKG_RELEASE:=.*/PKG_RELEASE:=1/" \
		-e "s/^PKG_HASH:=.*/PKG_HASH:=$hash/" \
		-e "s/^GO_VERSION:=.*/GO_VERSION:=$go/" -e "s/^GO_HASH:=.*/GO_HASH:=$gohash/"
fi
if [ "$cri" != "$oldcri" ]; then
	curl -fsSL --retry 3 -o "$d/cri.tar.gz" "https://github.com/kubernetes-sigs/cri-tools/archive/refs/tags/v$cri.tar.gz"
	hash=$(sha256sum "$d/cri.tar.gz" | cut -d' ' -f1)
	set -- "$@" -e "s/^CRICTL_VERSION:=.*/CRICTL_VERSION:=$cri/" -e "s/^CRICTL_RELEASE:=.*/CRICTL_RELEASE:=1/" \
		-e "s/^CRICTL_HASH:=.*/CRICTL_HASH:=$hash/"
fi
sed -i "$@" $mk
echo "Kubernetes $new, crictl $cri"
