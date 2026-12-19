// Modem access shared by the rpcd plugin (ubus object lte-modem) and the Telegram bot: uqmi for state and
// operating mode, sms_tool for reading and deleting SMS and for AT commands, AT+CMGS on the AT port for sending
// (sms_tool sends GSM 7-bit only). One lock serialises the callers: two programs reading the same QMI device or
// AT port take each other's answers.
'use strict';

import { open, popen, readfile, writefile, unlink, mkdir } from 'fs';
import { cursor } from 'uci';
import { connect } from 'ubus';

const RUN = '/tmp/lte-modem';

function list(v) {
	return type(v) == 'array' ? v : (v ? [ v ] : []);
}

function conf() {
	const c = cursor();
	const m = c.get_all('lte-modem', 'modem') ?? {};
	const t = c.get_all('lte-modem', 'telegram') ?? {};

	return {
		device: m.device ?? '/dev/cdc-wdm0',
		at_port: m.at_port ?? '/dev/ttyUSB2',
		iface: m.interface ?? 'wwan',
		wan_iface: t.wan_interface ?? 'wan',
		storage: length(list(m.storage)) ? list(m.storage) : [ 'ME', 'SM' ],
		// Test hooks: the lab has no modem.
		uqmi: m.uqmi ?? 'uqmi',
		sms_tool: m.sms_tool ?? 'sms_tool',
		ip_url: m.ip_url ?? 'https://ip.3322.net',
		tg: {
			enabled: t.enabled == '1',
			token: t.token ?? '',
			chats: filter(list(t.chat_id), length),
			interval: max(10, +t.sms_interval || 30),
			notify_wan: t.notify_wan != '0',
			api: t.api ?? 'https://api.telegram.org',
		},
	};
}

function sq(s) {
	return "'" + replace('' + s, "'", "'\\''") + "'";
}

// run(argv, quiet): output and exit code; quiet drops stderr.
function run(argv, quiet) {
	const p = popen(join(' ', map(argv, sq)) + (quiet ? ' 2>/dev/null' : ' 2>&1'));
	if (!p)
		return { rc: -1, out: '' };
	const out = p.read('all') ?? '';
	return { rc: p.close(), out };
}

function parse(s) {
	try {
		return json(s);
	}
	catch (e) {
		return null;
	}
}

function locked(fn) {
	const f = open('/var/lock/lte-modem.lock', 'we');
	f?.lock('x');
	const r = fn();
	f?.close();
	return r;
}

// One uqmi run for several requests: one JSON value per line.
function qmi(c, args) {
	return map(split(trim(run([ c.uqmi, '-s', '-d', c.device, '-t', '3000', ...args ], true).out), '\n'), parse);
}

function at_tool(c, args) {
	return run([ c.sms_tool, '-d', c.at_port, ...args ]);
}

let bus;

function call(obj, method, args) {
	if (!bus)
		bus = connect();
	return bus?.call(obj, method, args ?? {});
}

// The device of the default IPv4 route with the lowest metric.
function default_dev() {
	let best;
	for (let l in split(readfile('/proc/net/route') ?? '', '\n')) {
		const f = map(split(l, '\t'), x => trim(x));
		if (f[1] == '00000000' && f[7] == '00000000' && (!best || +f[6] < best[1]))
			best = [ f[0], +f[6] ];
	}
	return best?.[0];
}

// The netifd interface on that device; the first one wins (wwan before qmi's wwan_4).
function default_route() {
	const dev = default_dev();
	for (let i in call('network.interface', 'dump')?.interface ?? [])
		if (dev && i.up && i.l3_device == dev)
			return i.interface;
	return dev;
}

// IPv4 address of an interface; qmi.sh puts it on the dynamic DHCP interface <name>_4.
function ipv4(name) {
	return call('network.interface.' + name, 'status')?.['ipv4-address']?.[0]?.address ??
		call('network.interface.' + name + '_4', 'status')?.['ipv4-address']?.[0]?.address;
}

// uqmi prints its errors as JSON strings too ("Unknown error").
function mode(v) {
	return index([ 'online', 'low_power', 'factory_test', 'offline', 'reset', 'shutting_down', 'persistent_low_power',
		'mode_only_low_power' ], v) >= 0;
}

function status() {
	const c = conf();
	let q, nw;
	locked(() => {
		q = qmi(c, [ '--get-device-operating-mode', '--get-signal-info', '--get-serving-system' ]);
		nw = at_tool(c, [ 'at', 'AT+QNWINFO' ]).out;
	});
	// +QNWINFO: "FDD LTE","00101","LTE BAND 3",1825
	const m = match(nw, /\+QNWINFO: "([^"]*)","([^"]*)","([^"]*)",(\d+)/);
	const i = call('network.interface.' + c.iface, 'status');

	return {
		mode: mode(q[0]) ? q[0] : null,
		signal: type(q[1]) == 'object' ? q[1] : null,
		serving: type(q[2]) == 'object' ? q[2] : null,
		access: m?.[1],
		band: m?.[3],
		channel: m ? +m[4] : null,
		interface: { name: c.iface, up: i?.up ?? false, ipv4: ipv4(c.iface) },
		default_route: default_route(),
	};
}

// Messages of all storages, newest first; multipart messages joined. id lists the parts as STORAGE:INDEX.
function sms_list() {
	const c = conf();
	let parts = [], err;
	locked(() => {
		for (let s in c.storage) {
			const r = at_tool(c, [ '-j', '-s', s, '-f', '%Y-%m-%d %H:%M:%S', 'recv' ]);
			const at = index(r.out, '{"msg":');
			const j = at >= 0 ? parse(substr(r.out, at)) : null;
			if (type(j?.msg) != 'array') {
				err = s + ': ' + (trim(r.out) || 'no answer from the modem');
				return;
			}
			for (let p in j.msg) {
				p.storage = s;
				push(parts, p);
			}
		}
	});
	if (err)
		return { error: err };

	let groups = {}, msgs = [];
	for (let p in parts) {
		const k = p.total > 1 ? join('|', [ p.storage, p.sender, p.reference, p.total ]) : p.storage + ':' + p.index;
		if (!groups[k])
			push(msgs, groups[k] = { total: p.total > 1 ? p.total : 1, parts: [] });
		push(groups[k].parts, p);
	}
	msgs = map(msgs, g => {
		const ps = sort(g.parts, (a, b) => a.part - b.part);
		return {
			id: join(',', map(ps, p => p.storage + ':' + p.index)),
			sender: ps[0].sender,
			timestamp: ps[0].timestamp,
			text: join('', map(ps, p => p.error ? '[' + p.error + ']' : p.content)),
			complete: length(ps) >= g.total,
		};
	});
	return { messages: sort(msgs, (a, b) => a.timestamp == b.timestamp ? 0 : (a.timestamp < b.timestamp ? 1 : -1)) };
}

function sms_delete(id) {
	const c = conf();
	const ids = split(id ?? '', ',');
	for (let i in ids)
		if (!match(i, /^[A-Z]{2}:[0-9]+$/) || index(c.storage, substr(i, 0, 2)) < 0)
			return { error: 'invalid message id: ' + i };

	// Not sms_tool delete: it ignores -s and deletes in whatever storage the last command selected.
	let err;
	locked(() => {
		for (let i in ids) {
			let r = at_tool(c, [ 'at', 'AT+CPMS="' + substr(i, 0, 2) + '"' ]);
			if (r.rc == 0)
				r = at_tool(c, [ 'at', 'AT+CMGD=' + substr(i, 3) ]);
			if (r.rc != 0) {
				err = i + ': ' + (trim(r.out) || 'delete failed');
				return;
			}
		}
	});
	return err ? { error: err } : { ok: true };
}

// UTF-8 to UTF-16 code units.
function utf16(s) {
	let u = [];
	for (let i = 0; i < length(s);) {
		const b = ord(s, i);
		const n = b < 0x80 ? 1 : (b >= 0xf0 ? 4 : (b >= 0xe0 ? 3 : 2));
		let cp = n == 1 ? b : b & (0x7f >> n);
		for (let k = 1; k < n; k++)
			cp = (cp << 6) | (ord(s, i + k) & 0x3f);
		i += n;
		if (cp > 0xffff) {
			cp -= 0x10000;
			push(u, 0xd800 | (cp >> 10), 0xdc00 | (cp & 0x3ff));
		}
		else
			push(u, cp);
	}
	return u;
}

// SMS-SUBMIT PDUs in UCS-2: one for up to 70 characters, else up to 10 parts of 67 with a concatenation header.
// Returns [ { len, pdu } ] (len: octets without the SMSC field, for AT+CMGS) or null.
function sms_pdus(number, text, ref) {
	const u = utf16(text);
	const per = length(u) <= 70 ? 70 : 67;
	let parts = [];
	for (let i = 0; i < length(u);) {
		let end = min(i + per, length(u));
		if (end < length(u) && (u[end - 1] & 0xfc00) == 0xd800)
			end--;
		push(parts, slice(u, i, end));
		i = end;
	}
	if (!length(parts) || length(parts) > 10)
		return null;

	const digits = ltrim(number, '+');
	const d = length(digits) % 2 ? digits + 'F' : digits;
	let addr = sprintf('%02X%s', length(digits), substr(number, 0, 1) == '+' ? '91' : '81');
	for (let i = 0; i < length(d); i += 2)
		addr += substr(d, i + 1, 1) + substr(d, i, 1);

	const multi = length(parts) > 1;
	return map(parts, (p, k) => {
		const udh = multi ? sprintf('050003%02X%02X%02X', ref & 0xff, length(parts), k + 1) : '';
		const ud = join('', map(p, x => sprintf('%04X', x)));
		// first octet: SMS-SUBMIT, relative validity (+ UDHI); MR 0; PID 0; DCS 08 (UCS-2); validity 4 days
		const tpdu = sprintf('%02X00%s0008AA%02X%s%s', multi ? 0x51 : 0x11, addr, (length(udh) + length(ud)) / 2, udh, ud);
		return { len: length(tpdu) / 2, pdu: '00' + tpdu };
	});
}

// AT+CMGS for each PDU. A background cat collects the answers in a file because ucode cannot read with a timeout.
function cmgs(port, pdus) {
	mkdir(RUN, 0700);
	const out = RUN + '/at.out';
	// No speed: a USB serial port keeps 9600 and GNU stty then fails the whole call.
	if (system('stty -F ' + sq(port) + ' raw -echo clocal 2>/dev/null') != 0)
		return 'cannot set up ' + port;
	writefile(out, '');
	// A reader left by a send that was killed would take half of the answers.
	system('[ -s ' + out + '.pid ] && kill $(cat ' + out + '.pid) 2>/dev/null');
	const pid = +trim(popen('cat ' + sq(port) + ' >> ' + out + ' 2>/dev/null & echo $! | tee ' + out + '.pid')?.read('all') ?? '');
	const tty = open(port, 'w');
	if (!pid || !tty)
		return 'cannot open ' + port;

	const put = text => {
		tty.write(text);
		tty.flush();
	};
	// send(text, wanted, ms): the new output once it matches wanted, else null
	const send = (text, wanted, ms) => {
		const from = length(readfile(out) ?? '');
		put(text);
		for (let t = 0; t <= ms; t += 200) {
			const got = substr(readfile(out) ?? '', from);
			if (match(got, wanted))
				return got;
			sleep(200);
		}
		return null;
	};

	// ESC ends a PDU prompt that an interrupted send may have left open.
	put('\x1b');
	sleep(300);
	let err = match(send('AT+CMGF=0\r', /(^|\n)(OK|ERROR)\r/, 3000) ?? '', /(^|\n)OK\r/) ? null : 'no answer to AT+CMGF=0';
	for (let i = 0; !err && i < length(pdus); i++) {
		if (!match(send('AT+CMGS=' + pdus[i].len + '\r', />|ERROR/, 5000) ?? '', />/)) {
			err = 'part ' + (i + 1) + ': no prompt from the modem';
			break;
		}
		const r = send(pdus[i].pdu + '\x1a', /\+CMGS:|ERROR/, 30000) ?? '';
		if (!match(r, /\+CMGS:/))
			err = 'part ' + (i + 1) + ': ' + (match(r, /\+CMS ERROR: *[0-9]+|ERROR/)?.[0] ?? 'no answer from the modem');
	}
	if (err)
		put('\x1b');
	tty.close();
	system('kill ' + pid);
	unlink(out);
	unlink(out + '.pid');
	return err;
}

function sms_send(number, text) {
	const c = conf();
	if (!match(number ?? '', /^\+?[0-9]{3,20}$/))
		return { error: 'invalid number' };
	const pdus = sms_pdus(number, text ?? '', time());
	if (!pdus)
		return { error: 'the text must have 1 to 670 characters' };
	const err = locked(() => cmgs(c.at_port, pdus));
	return err ? { error: err } : { ok: true, parts: length(pdus) };
}

// Airplane mode: radio off (AT+CFUN=4) with the interface down; AT+CFUN=1 and ifup end it (netifd does not re-dial by
// itself). The EC20 answered "Unknown error" to uqmi --set-device-operating-mode low_power; QMI reports CFUN=4 as low_power.
function set_mode(airplane) {
	const c = conf();
	if (airplane)
		call('network.interface.' + c.iface, 'down');
	let r, q;
	locked(() => {
		r = at_tool(c, [ 'at', airplane ? 'AT+CFUN=4' : 'AT+CFUN=1' ]);
		q = qmi(c, [ '--get-device-operating-mode' ]);
	});
	if (!airplane)
		call('network.interface.' + c.iface, 'up');
	if (r.rc != 0)
		return { error: trim(r.out) || 'AT+CFUN failed' };
	return mode(q[0]) ? { mode: q[0] } : { error: 'no answer from the modem' };
}

function at(command) {
	const c = conf();
	if (!match(command ?? '', /^AT[^\r\n]{0,250}$/i))
		return { error: 'one line starting with AT' };
	const r = locked(() => at_tool(c, [ '-D', 'at', command ]));
	return { output: r.out, rc: r.rc };
}

// Public addresses of the WAN and the LTE uplink. IPv4 as the internet sees it, asked through the uplink's device
// (both can sit behind carrier-grade NAT); global IPv6 addresses and prefixes from netifd (no NAT66), from every
// interface on that device (wan_6, and wwan itself, where qmi.sh puts the IPv6 address).
function public_ip() {
	const c = conf();
	const all = call('network.interface', 'dump')?.interface ?? [];
	let r = { default_route: default_route(), uplinks: [] };
	for (let name in uniq([ c.wan_iface, c.iface ])) {
		const i = filter(all, x => x.interface == name)[0];
		const dev = i?.up ? i.l3_device : null;
		let u = { interface: name, up: !!dev, ipv4: null, address: null, ipv6: [], ipv6_prefix: [] };
		if (dev) {
			const v4 = trim(run([ 'curl', '-4', '-s', '-m', '5', '--interface', dev, c.ip_url ], true).out);
			u.ipv4 = match(v4, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/) ? v4 : null;
			for (let j in all) {
				if (!j.up || j.l3_device != dev)
					continue;
				if (!u.address)
					u.address = j['ipv4-address']?.[0]?.address;
				for (let a in j['ipv6-address'] ?? [])
					if (match(a.address, /^[23]/))
						push(u.ipv6, a.address);
				for (let p in j['ipv6-prefix'] ?? [])
					if (match(p.address, /^[23]/))
						push(u.ipv6_prefix, p.address + '/' + p.mask);
			}
		}
		push(r.uplinks, u);
	}
	return r;
}

export { conf, default_route, status, sms_list, sms_delete, sms_pdus, sms_send, set_mode, at, public_ip };
