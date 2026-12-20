// SIP over UDP, IMS AKA (Digest AKAv1-MD5, RFC 3310) and sec-agree (TS 33.203) for vowifid: registration, requests
// (MESSAGE) and incoming requests; the lab P-CSCF uses the same message code. See docs/plans/2026-12-19-vowifi.md,
// phase 3.
import { md5 } from 'digest';
import { readfile, popen } from 'fs';
import * as socket from 'socket';

const COMPACT = { v: 'via', f: 'from', t: 'to', i: 'call-id', m: 'contact', l: 'content-length', c: 'content-type',
	k: 'supported', s: 'subject', e: 'content-encoding' };
const AUTH = { 'hmac-sha-1-96': 'hmac(sha1)', 'hmac-md5-96': 'hmac(md5)' };
const OFFERS = [ [ 'hmac-sha-1-96', 'aes-cbc' ], [ 'hmac-sha-1-96', 'null' ], [ 'hmac-md5-96', 'aes-cbc' ],
	[ 'hmac-md5-96', 'null' ] ];
const EXPIRES = 600000;
// TODO(tech-debt): docs/plans/2026-12-19-vowifi.md "Tech debt", SIP over UDP only (no TCP above 1300 bytes).
// pairs of ports (client, server) for SIP; the firewall lets the IMS reach them through the tunnel (vowifi0), see
// /usr/share/nftables.d/chain-pre/input/30-vowifi.nft
const PORTS = 50600, PAIRS = 50;

const hexrand = n => hexenc(readfile('/dev/urandom', n));
const token = () => hexrand(8);
const host = a => index(a, ':') >= 0 ? '[' + a + ']' : a;

// A SIP message: { method, uri } or { status, reason }, headers { name: [ values ] } (lower case, compact forms
// expanded) and body; null if data is none.
function parse(data) {
	const end = index(data ?? '', '\r\n\r\n');
	if (end < 0)
		return null;
	const lines = split(substr(data, 0, end), '\r\n');
	const first = shift(lines);
	let m = { headers: {}, body: substr(data, end + 4) }, s;
	if ((s = match(first, /^SIP\/2\.0 ([0-9][0-9][0-9]) (.*)$/))) {
		m.status = +s[1];
		m.reason = s[2];
	}
	else if ((s = match(first, /^([A-Z]+) ([^ ]+) SIP\/2\.0$/))) {
		m.method = s[1];
		m.uri = s[2];
	}
	else
		return null;
	for (let l in lines) {
		const h = match(l, /^([^: \t]+)[ \t]*:[ \t]*(.*)$/);
		if (!h)
			continue;
		const n = COMPACT[lc(h[1])] ?? lc(h[1]);
		if (!m.headers[n])
			m.headers[n] = [];
		push(m.headers[n], h[2]);
	}
	if (m.headers['content-length'])
		m.body = substr(m.body, 0, +m.headers['content-length'][0]);
	return m;
}

const header = (m, n) => m?.headers?.[n]?.[0];

// the URI of a From, To, Contact or P-Asserted-Identity value
function uri_of(v) {
	const m = match(v ?? '', /<([^>]*)>/);
	return m ? m[1] : trim(split(v ?? '', ';')[0]);
}

function message(first, headers, body) {
	body = body ?? '';
	return first + '\r\n' + join('', map(headers, h => h + '\r\n')) + 'Content-Length: ' + length(body) + '\r\n\r\n' + body;
}

// The response to a request: its Via, From, To (tagged), Call-ID and CSeq, then headers.
function reply(req, status, reason, headers, body) {
	let to = header(req, 'to');
	if (!match(to, /;[ \t]*tag=/))
		to += ';tag=' + token();
	let hs = map(req.headers.via ?? [], v => 'Via: ' + v);
	push(hs, 'From: ' + header(req, 'from'), 'To: ' + to, 'Call-ID: ' + header(req, 'call-id'),
		'CSeq: ' + header(req, 'cseq'));
	return message('SIP/2.0 ' + status + ' ' + reason, [ ...hs, ...(headers ?? []) ], body);
}

// key=value parameters separated by commas or semicolons; keys in lower case, quotes removed, bare keys true.
function params(s) {
	let r = {}, m;
	while ((m = match(s ?? '', /^[ \t,;]*([A-Za-z0-9_.+-]+)([ \t]*=[ \t]*("[^"]*"|[^,; \t]*))?/)) && length(m[0])) {
		r[lc(m[1])] = m[3] == null ? true : replace(m[3], /^"|"$/g, '');
		s = substr(s, length(m[0]));
	}
	return r;
}

// Digest response (RFC 2617, qop auth or none); the password may be binary (RES, RFC 3310).
function digest(user, realm, password, method, uri, nonce, qop, nc, cnonce) {
	const ha1 = md5(user + ':' + realm + ':' + password), ha2 = md5(method + ':' + uri);
	return qop ? md5(ha1 + ':' + nonce + ':' + nc + ':' + cnonce + ':auth:' + ha2) : md5(ha1 + ':' + nonce + ':' + ha2);
}

// ip xfrm commands for the four sec-agree SAs (TS 33.203 7.1) and the policies of the two outbound ones, from the
// local side: local and remote are { addr, port_c, port_s, spi_c, spi_s }; an SA's SPI is the one its receiver chose.
// No inbound policies: the packets come out of the ePDG tunnel, whose policy the kernel checks them against (a
// transport-mode policy would fail on the tunnel SA in the same secpath), so the SAs decrypt but do not filter.
function sa_commands(local, remote, alg, ealg, ik, ck) {
	const key = alg == 'hmac-sha-1-96' ? '0x' + ik + '00000000' : '0x' + ik;
	const enc = ealg == 'aes-cbc' ? [ 'cbc(aes)', '0x' + ck ] : [ 'cipher_null', '' ];
	let add = [], del = [];
	for (let f in [
		[ 'out', local.addr, local.port_c, remote.addr, remote.port_s, remote.spi_s ],
		[ 'out', local.addr, local.port_s, remote.addr, remote.port_c, remote.spi_c ],
		[ 'in', remote.addr, remote.port_s, local.addr, local.port_c, local.spi_c ],
		[ 'in', remote.addr, remote.port_c, local.addr, local.port_s, local.spi_s ] ]) {
		const id = [ 'src', f[1], 'dst', f[3] ], sel = [ ...id, 'proto', 'udp', 'sport', '' + f[2], 'dport', '' + f[4],
			'dir', f[0] ], spi = sprintf('0x%x', f[5]);
		push(add, [ 'ip', 'xfrm', 'state', 'add', ...id, 'proto', 'esp', 'spi', spi, 'mode', 'transport', 'auth-trunc',
			AUTH[alg], key, '96', 'enc', ...enc ]);
		push(del, [ 'ip', 'xfrm', 'state', 'delete', ...id, 'proto', 'esp', 'spi', spi ]);
		if (f[0] == 'out') {
			push(add, [ 'ip', 'xfrm', 'policy', 'add', ...sel, 'tmpl', ...id, 'proto', 'esp', 'spi', spi, 'mode', 'transport' ]);
			push(del, [ 'ip', 'xfrm', 'policy', 'delete', ...sel ]);
		}
	}
	return { add, del };
}

function run(cmds) {
	let ok = true;
	for (let c in cmds)
		if (system(c) != 0)
			ok = false;
	return ok;
}

// Removes every transport-mode SA and policy (vowifid's; charon's are tunnel mode), e.g. after a crash.
function cleanup() {
	system('ip xfrm state deleteall mode transport 2>/dev/null');
	const p = popen('ip xfrm policy list 2>/dev/null');
	const out = p?.read('all') ?? '';
	p?.close();
	let sel, dir;
	for (let l in split(out, '\n')) {
		if (index(l, 'src ') == 0)
			sel = split(trim(l), /[ \t]+/);
		else if (match(l, /^[ \t]+dir /))
			dir = split(trim(l), /[ \t]+/)[1];
		else if (sel && index(l, 'mode transport') >= 0) {
			system([ 'ip', 'xfrm', 'policy', 'delete', ...sel, 'dir', dir ]);
			sel = null;
		}
	}
}

// IMS identities of a USIM without ISIM (TS 23.003 13.3) from sim_identity()
function identity(id) {
	const mnc = length(id.mnc) == 2 ? '0' + id.mnc : id.mnc;
	const domain = sprintf('ims.mnc%s.mcc%s.3gppnetwork.org', mnc, id.mcc);
	return { user: id.imsi, impi: id.imsi + '@' + domain, impu: 'sip:' + id.imsi + '@' + domain, domain,
		instance: id.imei ? sprintf('urn:gsma:imei:%s-%s-0', substr(id.imei, 0, 8), substr(id.imei, 8, 6)) : null };
}

function udp(addr, port) {
	const s = socket.create(index(addr, ':') >= 0 ? socket.AF_INET6 : socket.AF_INET, socket.SOCK_DGRAM);
	return s?.bind({ address: addr, port }) ? s : null;
}

function fail(r, error) {
	r.state = 'failed';
	r.error = error;
	return r;
}

// Client transactions over UDP (RFC 3261 17.1): cb(response) gets the final response, or null after the
// retransmissions (1, 2, 4, 8, 16 s) went unanswered.
function transmit(r, tx) {
	r.sc.send(tx.data, 0, { address: r.pcscf, port: r.port });
}

function start(r, data, call_id, cseq, cb) {
	r.tx[call_id] = { data, cseq, at: time(), tries: 0, cb };
	transmit(r, r.tx[call_id]);
}

function send_register(r, auth) {
	const idn = r.idn, l = r.local;
	let hs = [
		sprintf('Via: SIP/2.0/UDP %s:%d;branch=z9hG4bK%s;rport', host(l.addr), l.port_c, token()),
		'Max-Forwards: 70',
		sprintf('From: <%s>;tag=%s', idn.impu, r.tag),
		sprintf('To: <%s>', idn.impu),
		'Call-ID: ' + r.call_id,
		sprintf('CSeq: %d REGISTER', ++r.cseq),
		sprintf('Contact: <sip:%s@%s:%d>;+g.3gpp.smsip%s', idn.user, host(l.addr), l.port_s,
			idn.instance ? ';+sip.instance="<' + idn.instance + '>"' : ''),
		'Expires: ' + EXPIRES,
		'Authorization: ' + auth,
		'Allow: MESSAGE, OPTIONS, NOTIFY',
		'Supported: path, gruu' + (r.sec ? ', sec-agree' : ''),
		'P-Access-Network-Info: IEEE-802.11;i-wlan-node-id=000000000000',
		'User-Agent: OpenWrt-vowifi'
	];
	if (r.sec) {
		push(hs, 'Require: sec-agree', 'Proxy-Require: sec-agree',
			'Security-Client: ' + join(', ', map(OFFERS, o => sprintf(
				'ipsec-3gpp;prot=esp;mod=trans;spi-c=%d;spi-s=%d;port-c=%d;port-s=%d;alg=%s;ealg=%s',
				l.spi_c, l.spi_s, l.port_c, l.port_s, o[0], o[1]))));
		if (r.verify)
			push(hs, 'Security-Verify: ' + r.verify);
	}
	start(r, message('REGISTER sip:' + idn.domain + ' SIP/2.0', hs), r.call_id, r.cseq, r.respond);
}

// The ipsec-3gpp offer with the highest q in Security-Server, with the raw header for Security-Verify.
function security_server(m) {
	let best;
	for (let v in m.headers['security-server'] ?? [])
		for (let o in split(v, ',')) {
			const p = params(o);
			if (p['ipsec-3gpp'] && (!best || +(p.q ?? 0) > +(best.q ?? 0)))
				best = p;
		}
	if (best)
		best.raw = join(', ', m.headers['security-server']);
	return best;
}

function challenge(r, m) {
	const ch = params(replace(header(m, 'www-authenticate') ?? '', /^[ \t]*Digest[ \t]+/i, ''));
	const b = b64dec(ch.nonce ?? '') ?? '';
	if (lc(ch.algorithm ?? '') != 'akav1-md5' || length(b) < 32)
		return fail(r, 'unsupported challenge');
	const v = r.aka(hexenc(substr(b, 0, 16)), hexenc(substr(b, 16, 16)));
	const cnonce = token(), qop = index(ch.qop ?? '', 'auth') >= 0;
	const uri = 'sip:' + r.idn.domain, realm = ch.realm ?? r.idn.domain;
	const auth = (pw, extra) => sprintf('Digest username="%s",realm="%s",uri="%s",nonce="%s",algorithm=AKAv1-MD5,response="%s"%s%s%s',
		r.idn.impi, realm, uri, ch.nonce, digest(r.idn.impi, realm, pw, 'REGISTER', uri, ch.nonce, qop, '00000001', cnonce),
		qop ? ',qop=auth,nc=00000001,cnonce="' + cnonce + '"' : '', ch.opaque ? ',opaque="' + ch.opaque + '"' : '', extra);
	if (v.auts)
		return send_register(r, auth('', ',auts="' + b64enc(hexdec(v.auts)) + '"'));
	if (!v.res)
		return fail(r, 'USIM: ' + v.error);
	if (r.sec) {
		const s = security_server(m);
		if (!s || !AUTH[s.alg] || !(s.ealg in [ null, 'null', 'aes-cbc' ]))
			return fail(r, 'no usable Security-Server');
		const remote = { addr: r.pcscf, port_c: +s['port-c'], port_s: +s['port-s'], spi_c: +s['spi-c'],
			spi_s: +s['spi-s'] };
		r.sa = sa_commands(r.local, remote, s.alg, s.ealg ?? 'null', v.ik, v.ck);
		if (!run(r.sa.add))
			return fail(r, 'cannot set up the sec-agree SAs');
		r.verify = s.raw;
		r.port = remote.port_s;
	}
	send_register(r, auth(hexdec(v.res), ''));
}

function registered(r, m) {
	let exp = +(header(m, 'expires') ?? EXPIRES);
	for (let c in m.headers.contact ?? [])
		for (let one in split(c, ','))
			if (index(one, ':' + r.local.port_s + '>') >= 0 && params(substr(one, index(one, '>') + 1)).expires)
				exp = +params(substr(one, index(one, '>') + 1)).expires;
	r.state = 'registered';
	r.expires = exp;
	// requests go through the P-CSCF (protected port with sec-agree) and the S-CSCF of the Service-Route
	r.route = [ sprintf('<sip:%s:%d;lr>', host(r.pcscf), r.port), ...(m.headers['service-route'] ?? []) ];
	r.registered_at = time();
	r.refresh_at = time() + (exp > 1200 ? exp - 600 : exp / 2);
	r.uris = [];
	for (let u in m.headers['p-associated-uri'] ?? [])
		for (let one in split(u, ','))
			push(r.uris, trim(replace(one, /^[ \t]*<|>.*$/g, '')));
}

// the final response to a REGISTER, null if none came
function response(r, m) {
	if (!m)
		fail(r, 'no answer from the P-CSCF');
	else if (m.status == 401 && r.state == 'registering')
		challenge(r, m);
	else if (m.status == 420 && r.sec && !r.verify) {
		r.sec = false;
		send_register(r, sprintf('Digest username="%s",realm="%s",uri="sip:%s",nonce="",response=""', r.idn.impi,
			r.idn.domain, r.idn.domain));
	}
	else if (m.status >= 200 && m.status < 300)
		registered(r, m);
	else
		fail(r, 'REGISTER: ' + m.status + ' ' + m.reason);
}

// A registration from the tunnel address local to the P-CSCF pcscf: { state: registering | registered | failed,
// error, uris (P-Associated-URI), expires, refresh_at }. aka(rand, autn) is sim_aka().
function register(idn, local, pcscf, aka) {
	const spi = () => 0x1000 + hex(hexrand(4)) % 0x7fff0000;
	let r = { idn, aka, local: { addr: local, spi_c: spi(), spi_s: spi() },
		pcscf, port: 5060, sec: true, call_id: token() + '@' + host(local), tag: token(), cseq: 0,
		state: 'registering', verify: null, tx: {}, route: [] };
	r.respond = m => response(r, m);
	// a free pair from a random one on: a refresh runs beside the registration it replaces
	for (let i = 0, k = hex(hexrand(1)); i < PAIRS && !r.ss; i++) {
		const p = PORTS + 2 * ((k + i) % PAIRS), sc = udp(local, p), ss = sc ? udp(local, p + 1) : null;
		if (ss) {
			r.sc = sc;
			r.ss = ss;
			r.local.port_c = p;
			r.local.port_s = p + 1;
		}
		else
			sc?.close();
	}
	if (!r.ss)
		return fail(r, 'no free SIP ports on ' + local);
	send_register(r, sprintf('Digest username="%s",realm="%s",uri="sip:%s",nonce="",response=""', idn.impi, idn.domain,
		idn.domain));
	return r;
}

// A request from the registered identity through the route of the registration: MESSAGE with an SMS, or the
// like; cb(final response or null).
function request(r, method, uri, headers, type, body, cb) {
	const l = r.local, call_id = token() + '@' + host(l.addr), from = r.uris?.[0] ?? r.idn.impu;
	let hs = [
		sprintf('Via: SIP/2.0/UDP %s:%d;branch=z9hG4bK%s;rport', host(l.addr), l.port_c, token()),
		'Max-Forwards: 70',
		...map(r.route, v => 'Route: ' + v),
		sprintf('From: <%s>;tag=%s', from, token()),
		sprintf('To: <%s>', uri),
		'Call-ID: ' + call_id,
		'CSeq: 1 ' + method,
		sprintf('P-Preferred-Identity: <%s>', from),
		'P-Access-Network-Info: IEEE-802.11;i-wlan-node-id=000000000000',
		...headers
	];
	if (type)
		push(hs, 'Content-Type: ' + type);
	start(r, message(method + ' ' + uri + ' SIP/2.0', hs, body), call_id, 1, cb);
}

// Reads one datagram from sock: a response ends its transaction; a request is answered, and returned when it is a
// MESSAGE with an SMS (TS 24.341) for the caller to handle. Calls are declined: no voice support.
function input(r, sock) {
	let from = {};
	const m = parse(sock.recv(65535, 0, from));
	if (!m)
		return null;
	if (m.status) {
		const tx = r.tx[header(m, 'call-id')];
		if (tx && m.status >= 200 && +split(header(m, 'cseq') ?? '', ' ')[0] == tx.cseq) {
			delete r.tx[header(m, 'call-id')];
			tx.cb(m);
		}
		return null;
	}
	if (m.method == 'ACK')
		return null;
	const sms = m.method == 'MESSAGE' && lc(header(m, 'content-type') ?? '') == 'application/vnd.3gpp.sms';
	const a = sms || m.method in [ 'OPTIONS', 'NOTIFY' ] ? [ 200, 'OK' ] : m.method == 'INVITE' ?
		[ 480, 'Temporarily Unavailable' ] : m.method == 'MESSAGE' ? [ 415, 'Unsupported Media Type' ] :
		[ 405, 'Method Not Allowed' ];
	sock.send(reply(m, a[0], a[1], m.method == 'OPTIONS' ? [ 'Allow: MESSAGE, OPTIONS, NOTIFY' ] : []), 0, from);
	return sms ? m : null;
}

// Retransmits pending requests, ends the unanswered ones.
function tick(r) {
	for (let id in keys(r.tx)) {
		const tx = r.tx[id];
		if (time() - tx.at < (1 << tx.tries))
			continue;
		if (++tx.tries > 5) {
			delete r.tx[id];
			tx.cb(null);
		}
		else {
			tx.at = time();
			transmit(r, tx);
		}
	}
}

function socks(r) {
	return filter([ r.sc, r.ss ], s => s);
}

function stop(r) {
	if (!r)
		return;
	for (let s in socks(r))
		s.close();
	r.sc = r.ss = null;
	if (r.sa)
		run(r.sa.del);
	r.sa = null;
}

export { parse, header, uri_of, message, reply, params, digest, sa_commands, run, cleanup, identity, register, request,
	input, tick, socks, stop };
