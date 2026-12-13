# Sourced by test/lab.sh check. Only the disposable VM receives these fixtures.
vm 'sh -s' <<'IPTV'
set -eu
cd /etc/iptv-channels
app=/usr/share/iptv-channels/iptv_channels.py
init=/etc/init.d/iptv-channels
proxy=/etc/init.d/rtp2httpd
root=http://127.0.0.1:15140
[ "$(uci get iptv-channels.feeds.enabled)" = 0 ]
[ "$(uci get rtp2httpd.@rtp2httpd[0].disabled)" = 1 ]
[ "$(uci get rtp2httpd.@rtp2httpd[0].external_m3u)" = file:///etc/iptv-channels/output/sctv.m3u ]
[ "$(uci get rtp2httpd.@rtp2httpd[0].external_m3u_update_interval)" = 60 ]
file_info() {
	python3 -IB -c 'import os, sys
for name in sys.argv[1:]:
    info = os.stat(name)
    assert info.st_mode & 0o777 == 0o600, name
    print(info.st_ino)' "$@"
}
file_info /etc/config/iptv-channels >/dev/null
[ ! -e /usr/share/iptv-channels/__pycache__ ]
[ ! -e /usr/share/iptv-channels/file_server.py ]
rtp2httpd -h 2>&1 | grep -q 'Version 3.17.2'
for page in iptv-channels rtp2httpd; do
	test -s "/www/luci-static/resources/view/$page.js"
	test -s "/usr/share/rpcd/acl.d/luci-app-$page.json"
done

backup=$(mktemp -d)
cp -p /etc/config/iptv-channels /etc/config/rtp2httpd "$backup/"
cleanup() {
	"$proxy" stop
	cp -p "$backup/iptv-channels" "$backup/rtp2httpd" /etc/config/
	"$init" reload
	rm -f input/lab.m3u input/lab.xml
	rm -rf "$backup"
}
trap cleanup EXIT
printf '#EXTM3U\n#EXTINF:-1,LabOne\nrtp://239.1.2.3:5000\n' > input/lab.m3u
printf '<tv><programme channel="1" start="20261213000000 +0800"><title>GuideOne</title></programme></tv>\n' > input/lab.xml
uci set iptv-channels.feeds.channels=/etc/iptv-channels/input/lab.m3u
uci set iptv-channels.feeds.guide=/etc/iptv-channels/input/lab.xml
uci set iptv-channels.feeds.format=m3u
uci set iptv-channels.feeds.enabled=1
uci set iptv-channels.feeds.channel_hours=1
uci set iptv-channels.feeds.guide_hours=1
uci commit iptv-channels
"$init" reload
"$init" start
[ "$(grep -c '/etc/init.d/iptv-channels scheduled$' /etc/crontabs/root)" = 1 ]
/etc/init.d/cron running
"$init" scheduled
stamp=$(file_info output/sctv.m3u output/sctv.txt output/epg.xml)
chmod 755 output
chmod 644 output/sctv.m3u output/sctv.txt output/epg.xml
python3 -IB "$app"
python3 -IB -c 'import os; assert os.stat("output").st_mode & 0o777 == 0o700'
[ "$(file_info output/sctv.m3u output/sctv.txt output/epg.xml)" = "$stamp" ]
uci set rtp2httpd.@rtp2httpd[0].disabled=0
uci set rtp2httpd.@rtp2httpd[0].external_m3u_update_interval=1
uci add_list rtp2httpd.@rtp2httpd[0].listen=127.0.0.1:15140
uci commit rtp2httpd
"$proxy" start
wait_for() {
	local attempt=0
	until uclient-fetch -q -T 2 -O - "$root/$1" 2>/dev/null | grep -Fq "$2"; do
		attempt=$((attempt+1))
		[ "$attempt" -lt 10 ] || { printf 'Missing %s in %s\n' "$2" "$1" >&2; return 1; }
		sleep 1
	done
}
wait_for playlist.m3u /LabOne
wait_for epg.xml GuideOne
pids=$(pidof rtp2httpd)
sed -i s/GuideOne/GuideTwo/ input/lab.xml
python3 -IB "$app" guide
wait_for epg.xml GuideTwo
sed -i s/LabOne/LabTwo/ input/lab.m3u
"$init" refresh
wait_for playlist.m3u /LabTwo
printf '#EXTM3U\n' > input/lab.m3u
printf '<tv>' > input/lab.xml
if python3 -IB "$app"; then exit 1; else [ "$?" = 1 ]; fi
wait_for playlist.m3u /LabTwo
wait_for epg.xml GuideTwo
[ "$(pidof rtp2httpd)" = "$pids" ]
[ "$(jsonfilter -i /var/run/iptv-channels/status.json -e @.guide.state)" = failed ]
uci delete iptv-channels.feeds.guide
uci commit iptv-channels
printf '#EXTM3U\n#EXTINF:-1,NoGuide\nrtp://239.1.2.3:5000\n' > input/lab.m3u
python3 -IB "$app" channels
wait_for playlist.m3u /NoGuide
if uclient-fetch -q -T 2 -O - "$root/epg.xml" >/dev/null 2>&1; then exit 1; fi
[ "$(pidof rtp2httpd)" = "$pids" ]
uci set iptv-channels.feeds.enabled=0
uci commit iptv-channels
"$init" reload
if grep -q '/etc/init.d/iptv-channels scheduled$' /etc/crontabs/root; then exit 1; fi
IPTV
ok "IPTV defaults, cron, hot playlist and guide updates, failure retention and stable proxy PIDs"
