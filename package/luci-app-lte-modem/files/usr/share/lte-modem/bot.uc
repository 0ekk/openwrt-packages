// Telegram bot of luci-app-lte-modem: pushes new SMS and WAN changes and answers commands, all for the chats in
// lte-modem.telegram.chat_id only. Long polling through curl, so no port is opened.
'use strict';

import * as lm from 'lte-modem';
import { popen, readfile, writefile, unlink, lsdir, mkdir, rename } from 'fs';

const RUN = '/tmp/lte-modem';
const OUTBOX = RUN + '/outbox';
// Keys of the messages that were pushed, so that a restart does not push them again.
const SEEN = '/etc/lte-modem.pushed';
const t = lm.conf().tg;

// Without chat IDs the bot answers nobody, but logs the ID of every chat that writes to it.
if (!match(t.token, /^[0-9]+:[A-Za-z0-9_-]+$/)) {
	warn('lte-modem: no valid bot token, stopping\n');
	exit(1);
}
mkdir(RUN, 0700);
mkdir(OUTBOX, 0700);

let online = true;

// After its first call ucode-mod-ubus leaves libubox's SIGTERM handler installed, which only ends a uloop: procd
// could then stop the bot only with SIGKILL. Back to the default before every wait, the bot spends its time there.
function stoppable() {
	signal('SIGTERM', 'default');
}

function api(method, body, secs) {
	// The token goes through a file, not the command line that ps shows.
	writefile(RUN + '/req.conf', 'url = "' + t.api + '/bot' + t.token + '/' + method + '"\n');
	writefile(RUN + '/req.json', sprintf('%J', body));
	stoppable();
	const p = popen('curl -s -m ' + (secs ?? 15) + ' -K ' + RUN + '/req.conf -H "Content-Type: application/json" --data-binary @' + RUN + '/req.json');
	const out = p?.read('all');
	p?.close();
	let r;
	try {
		r = json(out);
	}
	catch (e) {}
	if (r?.ok) {
		if (!online)
			warn('lte-modem: Telegram reachable again\n');
		online = true;
		return r.result;
	}
	// One line per outage, not one per try.
	if (online || r?.description)
		warn('lte-modem: ' + method + ': ' + (r?.description ?? 'no answer from Telegram') + '\n');
	online = r != null;
	return null;
}

// clip(s, n): at most n bytes, cut at a UTF-8 character boundary
function clip(s, n) {
	if (length(s) <= n)
		return s;
	let e = n;
	while (e > 0 && (ord(s, e) & 0xc0) == 0x80)
		e--;
	return substr(s, 0, e) + '…';
}

function say(chat, text) {
	return api('sendMessage', { chat_id: chat, text: clip(text, 4000), disable_web_page_preview: true }) != null;
}

function broadcast(text) {
	let ok = true;
	for (let chat in t.chats)
		ok = say(chat, text) && ok;
	return ok;
}

function fmt_sms(m) {
	return m.timestamp + ' from ' + m.sender + ' [' + m.id + ']' + (m.complete ? '' : ' (incomplete)') + '\n' + m.text;
}

function fmt_vowifi(v) {
	if (!v.installed)
		return 'VoWiFi: not installed';
	if (!v.enabled)
		return 'VoWiFi: off';
	const ims = v.ims ?? {};
	return 'VoWiFi: tunnel ' + v.state + (v.epdg ? ' (ePDG ' + v.epdg + ')' : '') + ', IMS ' + (ims.state ?? '?') +
		(length(ims.uris ?? []) ? ' as ' + join(', ', ims.uris) : '') + (ims.error ? ' (' + ims.error + ')' : '');
}

function fmt_status(s) {
	const sig = s.signal ?? {}, sv = s.serving ?? {}, i = s.interface;
	const v = (x, unit) => x == null ? '?' : (type(x) == 'double' ? sprintf('%.1f', x) : x) + ' ' + unit;
	return join('\n', [
		'Mode: ' + (s.mode ?? '?'),
		'Network: ' + (sv.plmn_description ?? '?') + ', ' + (sv.registration ?? '?') + (sv.roaming ? ', roaming' : ''),
		'Band: ' + (s.band ? s.band + ' (' + s.access + ', channel ' + s.channel + ')' : '?'),
		'Signal: RSRP ' + v(sig.rsrp, 'dBm') + ', RSRQ ' + v(sig.rsrq, 'dB') + ', SINR ' + v(sig.snr, 'dB') + ', RSSI ' + v(sig.rssi, 'dBm'),
		i.name + ': ' + (i.up ? 'up' + (i.ipv4 ? ', ' + i.ipv4 : '') : 'down'),
		'Default route: ' + (s.default_route ?? 'none'),
		...(s.vowifi?.installed ? [ fmt_vowifi(s.vowifi) ] : []),
	]);
}

function fmt_ip(r) {
	return join('\n\n', map(r.uplinks, u => !u.up ? u.interface + ': down' : join('\n', [
		u.interface + (u.interface == r.default_route ? ' (default route)' : ''),
		'IPv4: ' + (u.ipv4 ?? 'unknown') + (u.address && u.address != u.ipv4 ? ' (address ' + u.address + ')' : ''),
		'IPv6: ' + (join(', ', u.ipv6) || 'none'),
		'IPv6 prefix: ' + (join(', ', u.ipv6_prefix) || 'none'),
	])));
}

const COMMANDS = [
	[ 'status', 'Modem and WAN state' ],
	[ 'ip', 'Public IPv4 and IPv6' ],
	[ 'sms', '[n] Last n messages (5)' ],
	[ 'read', '<id> One message' ],
	[ 'send', '<number> <text> Send an SMS' ],
	[ 'del', '<id> Delete a message' ],
	[ 'airplane', 'on|off Airplane mode' ],
	[ 'vowifi', '[on|off] Wi-Fi calling (VoWiFi) or its state' ],
];
const HELP = join('\n', map(COMMANDS, c => '/' + c[0] + ' ' + c[1]));

let ignored = {};

function handle(msg) {
	const chat = '' + msg.chat.id;
	if (index(t.chats, chat) < 0) {
		if (!ignored[chat])
			warn('lte-modem: ignoring chat ' + chat + '\n');
		ignored[chat] = true;
		return;
	}
	// ucode regexes are POSIX: no \s inside brackets, and . also matches a newline.
	const m = match(msg.text, /^\/([a-z]+)(@[A-Za-z0-9_]+)?(\s+(.*))?$/);
	const arg = trim(m?.[4] ?? '');
	let r, a;

	switch (m?.[1]) {
	case 'status':
		return say(chat, fmt_status(lm.status()));
	case 'ip':
		return say(chat, fmt_ip(lm.public_ip()));
	case 'sms':
		r = lm.sms_list();
		if (r.error)
			return say(chat, 'Error: ' + r.error);
		a = slice(r.messages, 0, min(20, max(1, +arg || 5)));
		return say(chat, length(a) ? join('\n\n', map(a, x => clip(fmt_sms(x), 600))) : 'No messages');
	case 'read':
		r = lm.sms_list();
		a = filter(r.messages ?? [], x => index(split(x.id, ','), arg) >= 0 || x.id == arg);
		return say(chat, r.error ? 'Error: ' + r.error : (length(a) ? fmt_sms(a[0]) : 'No message ' + arg));
	case 'send':
		a = match(arg, /^(\+?[0-9]{3,20})\s+(.+)$/);
		if (!a)
			return say(chat, 'Usage: /send <number> <text>');
		r = lm.sms_send(a[1], a[2]);
		return say(chat, r.error ? 'Not sent: ' + r.error : 'Sent to ' + a[1] + ' (' + r.parts + ' part(s)' +
			(r.via == 'ims' ? ', over VoWiFi' : '') + ')');
	case 'del':
		r = lm.sms_delete(arg);
		return say(chat, r.error ? 'Error: ' + r.error : 'Deleted ' + arg);
	case 'airplane':
		if (arg != 'on' && arg != 'off')
			return say(chat, 'Usage: /airplane on|off');
		r = lm.set_mode(arg == 'on');
		return say(chat, r.error ? 'Error: ' + r.error : 'Mode: ' + r.mode);
	case 'vowifi':
		if (arg && arg != 'on' && arg != 'off')
			return say(chat, 'Usage: /vowifi [on|off]');
		r = arg ? lm.set_vowifi(arg == 'on') : lm.vowifi();
		return say(chat, r.error ? 'Error: ' + r.error : fmt_vowifi(r));
	default:
		return say(chat, HELP);
	}
}

let seen, first = {};

function save_seen() {
	const k = keys(seen);
	writefile(SEEN + '.new', join('\n', slice(k, max(0, length(k) - 500))) + '\n');
	rename(SEEN + '.new', SEEN);
}

// A multipart message is pushed once complete, or after 5 minutes with the parts that came.
function check_sms() {
	const r = lm.sms_list();
	if (r.error)
		return;
	if (seen == null) {
		seen = {};
		const f = readfile(SEEN);
		for (let k in split(trim(f ?? ''), '\n'))
			if (k)
				seen[k] = true;
		// First start: what is there now counts as pushed.
		if (f == null) {
			for (let m in r.messages)
				seen[m.id + '|' + m.sender + '|' + m.timestamp] = true;
			return save_seen();
		}
	}
	const now = time();
	let pushed = false;
	for (let m in reverse(r.messages)) {
		const k = m.id + '|' + m.sender + '|' + m.timestamp;
		if (seen[k])
			continue;
		if (!m.complete) {
			first[k] = first[k] ?? now;
			if (now - first[k] < 300)
				continue;
		}
		if (!broadcast('SMS ' + fmt_sms(m)))
			break;
		seen[k] = pushed = true;
	}
	if (pushed)
		save_seen();
}

// Files written by /etc/hotplug.d/iface/95-lte-modem: "<date> <time> <interface> up|down". A state that repeats the
// last one sent is dropped: netifd reports ifdown twice for one "ifdown wan".
let wan_state = {};

function flush_outbox() {
	for (let f in sort(lsdir(OUTBOX) ?? [])) {
		const ev = trim(readfile(OUTBOX + '/' + f) ?? '');
		// "<date> <time> <zone> <interface> <state>", see the hotplug script
		const w = split(ev, ' '), n = length(w), ifc = w[n - 2], st = w[n - 1];
		if (n >= 4 && wan_state[ifc] != st) {
			if (!broadcast('WAN ' + ev + ', default route now: ' + (lm.default_route() ?? 'none')))
				return;
			wan_state[ifc] = st;
		}
		unlink(OUTBOX + '/' + f);
	}
}

// offset stays null until Telegram answers once (at boot the WAN may not be up yet): commands sent while the bot
// was not running are dropped then, an old /airplane or /send should not run now.
let offset = null, commands_set = false, next_sms = 0;
while (true) {
	flush_outbox();
	if (time() >= next_sms) {
		check_sms();
		next_sms = time() + t.interval;
	}
	if (!commands_set)
		commands_set = api('setMyCommands', { commands: map(COMMANDS, c => ({ command: c[0], description: c[1] })) }) != null;
	if (offset == null) {
		const old = api('getUpdates', { offset: -1, timeout: 0 });
		if (old == null) {
			stoppable();
			sleep(5000);
			continue;
		}
		offset = length(old) ? old[length(old) - 1].update_id + 1 : 0;
	}
	const ups = api('getUpdates', { offset, timeout: min(25, t.interval), allowed_updates: [ 'message' ] }, 40);
	if (ups == null) {
		stoppable();
		sleep(5000);
		continue;
	}
	for (let u in ups) {
		offset = u.update_id + 1;
		if (type(u.message?.text) == 'string')
			handle(u.message);
	}
}
