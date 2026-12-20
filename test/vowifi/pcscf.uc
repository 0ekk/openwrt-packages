// Lab P-CSCF for test/vowifi/check.sh, in netns ims on 10.46.1.1 and fd46:1::1: IMS AKA with milenage.uc,
// sec-agree with its own transport SAs, 420 to sec-agree while /tmp/epdg/no-sec-agree exists, contacts granted
// ARGV[0] seconds (default 600000). It is the SMS centre +15550000000 too: answers MO SMS with RP-ACK (RP-ERROR
// while /tmp/epdg/rp-error exists) and sends each TPDU (hex line) of /tmp/epdg/mt to the last registered UE.
// Events go to /tmp/epdg/pcscf.log.
import * as socket from 'socket';
import * as ims from 'vowifi.ims';
import * as sms from 'vowifi.sms';
import { vector } from 'milenage';
import { open, readfile, access, unlink } from 'fs';

const EXPIRES = +(ARGV[0] ?? 600000), PORT_C = 5062, PORT_S = 5064;
// new SPIs for every challenge: the UE keeps the SAs of its current registration while it refreshes
const spi = () => 0x1000 + hex(hexenc(readfile('/dev/urandom', 3)));
const SMSC = '+15550000000', SMSC_URI = 'sip:' + SMSC + '@lab.invalid';
let sqn = 32, ues = {}, socks = [], last, mr = 0;
ims.cleanup();

function log(...a) {
	const f = open('/tmp/epdg/pcscf.log', 'a');
	f.write(join(' ', a) + '\n');
	f.close();
}

for (let addr in [ '10.46.1.1', 'fd46:1::1' ])
	for (let port in [ 5060, PORT_C, PORT_S ]) {
		const s = socket.create(index(addr, ':') >= 0 ? socket.AF_INET6 : socket.AF_INET, socket.SOCK_DGRAM);
		s.bind({ address: addr, port });
		push(socks, [ s, socket.POLLIN, { addr, port } ]);
	}

function challenge(m, from, me, ue, user) {
	const rand = readfile('/dev/urandom', 16), q = vector(rand, hexdec(sprintf('%012X', ++sqn)));
	const nonce = b64enc(rand + q.autn);
	let hs = [ sprintf('WWW-Authenticate: Digest realm="%s",nonce="%s",algorithm=AKAv1-MD5,qop="auth"',
		split(user, '@')[1], nonce) ];
	if (ue?.sa)
		ims.run(ue.sa.del);
	ue = ues[user] = { nonce, xres: q.xres, sec: null };
	const sc = ims.header(m, 'security-client');
	if (sc && !access('/tmp/epdg/no-sec-agree')) {
		const o = ims.params(split(sc, ',')[0]);
		const local = { addr: me.addr, port_c: PORT_C, port_s: PORT_S, spi_c: spi(), spi_s: spi() };
		const remote = { addr: from.address, port_c: +o['port-c'], port_s: +o['port-s'], spi_c: +o['spi-c'],
			spi_s: +o['spi-s'] };
		ue.sa = ims.sa_commands(local, remote, o.alg, o.ealg, hexenc(q.ik), hexenc(q.ck));
		ims.run(ue.sa.add);
		ue.sec = sprintf('ipsec-3gpp;q=0.1;prot=esp;mod=trans;spi-c=%d;spi-s=%d;port-c=%d;port-s=%d;alg=%s;ealg=%s',
			local.spi_c, local.spi_s, PORT_C, PORT_S, o.alg, o.ealg);
		push(hs, 'Security-Server: ' + ue.sec);
		log('challenge', user, o.alg, o.ealg);
	}
	else
		log('challenge', user, 'no-sec-agree');
	return [ 401, 'Unauthorized', hs ];
}

function register(m, from, me) {
	const a = ims.params(replace(ims.header(m, 'authorization') ?? '', /^Digest[ \t]+/, ''));
	const user = a.username, ue = ues[user];
	if (match(ims.header(m, 'require') ?? '', /sec-agree/) && access('/tmp/epdg/no-sec-agree')) {
		log('420', user);
		return [ 420, 'Bad Extension', [ 'Unsupported: sec-agree' ] ];
	}
	if (a.auts) {
		log('auts', user);
		return challenge(m, from, me, ue, user);
	}
	if (!ue || !a.response || a.nonce != ue.nonce)
		return challenge(m, from, me, ue, user);
	const ok = a.response == ims.digest(user, a.realm, ue.xres, 'REGISTER', a.uri, a.nonce, a.qop, a.nc, a.cnonce);
	const prot = me.port == PORT_S;
	if (!ok || (ue.sec && (!prot || ims.header(m, 'security-verify') != ue.sec))) {
		log('403', user, ok ? 'unprotected' : 'wrong response');
		return [ 403, 'Forbidden', [] ];
	}
	ue.contact = ims.header(m, 'contact');
	last = ue;
	log('registered', user, prot ? 'protected' : 'plain', from.address, ims.header(m, 'cseq'));
	return [ 200, 'OK', [ sprintf('Contact: %s;expires=%d', replace(ue.contact, /;expires=[0-9]+/, ''), EXPIRES),
		'P-Associated-URI: <sip:+15550001234@lab.invalid>, <tel:+15550001234>' ] ];
}

// a MESSAGE with an RP message to the UE at its contact, from the protected client port with sec-agree
function to_ue(ue, rp) {
	const c = match(ue.contact, /<sip:([^@>]+)@\[?([^\]>]+?)\]?:([0-9]+)/), v6 = index(c[2], ':') >= 0;
	const me = { addr: v6 ? 'fd46:1::1' : '10.46.1.1', port: ue.sec ? PORT_C : 5060 };
	const s = filter(socks, x => x[2].addr == me.addr && x[2].port == me.port)[0][0], id = hexenc(readfile('/dev/urandom', 8));
	s.send(ims.message(sprintf('MESSAGE sip:%s@%s:%s SIP/2.0', c[1], v6 ? '[' + c[2] + ']' : c[2], c[3]), [
		sprintf('Via: SIP/2.0/UDP %s:%d;branch=z9hG4bK%s', v6 ? '[' + me.addr + ']' : me.addr, me.port, id),
		'Max-Forwards: 70', 'From: <' + SMSC_URI + '>;tag=' + id, 'To: <sip:+15550001234@lab.invalid>',
		'Call-ID: ' + id + '@lab.invalid', 'CSeq: 1 MESSAGE', 'P-Asserted-Identity: <' + SMSC_URI + '>',
		'Content-Type: application/vnd.3gpp.sms' ], rp), 0, { address: c[2], port: +c[3] });
}

function message(m) {
	const rp = sms.rp_parse(m.body);
	if (rp?.type == 'data' && !rp.to_ms) {
		const d = sms.tpdu_decode(rp.tpdu);
		log('mo', d.addr, rp.smsc, m.uri, d.text);
		const answer = access('/tmp/epdg/rp-error') ? sms.rp_error(true, rp.mr, 41) : sms.rp_ack(true, rp.mr);
		return [ 202, 'Accepted', [], () => to_ue(last, answer) ];
	}
	if (rp?.type == 'ack' && !rp.to_ms) {
		log('mt-ack', rp.mr, m.uri, ims.header(m, 'in-reply-to') ? 'in-reply-to' : 'no-in-reply-to');
		return [ 200, 'OK', [] ];
	}
	log('message?', hexenc(m.body));
	return [ 400, 'Bad Request', [] ];
}

while (true) {
	for (let l in split(trim(readfile('/tmp/epdg/mt') ?? ''), '\n'))
		if (length(l) && last) {
			to_ue(last, sms.rp_data(true, ++mr, SMSC, hexdec(l)));
			log('mt', mr);
		}
	unlink('/tmp/epdg/mt');
	// fresh tuples: poll() writes the returned events into the ones it is given
	for (let e in socket.poll(1000, ...map(socks, s => [ s[0], socket.POLLIN, s[2] ]))) {
		if (!(e[1] & socket.POLLIN))
			continue;
		let from = {};
		const m = ims.parse(e[0].recv(65535, 0, from));
		if (m?.status)
			log('response', m.status, ims.header(m, 'cseq'));
		if (!m?.method)
			continue;
		const r = m.method == 'REGISTER' ? register(m, from, e[2]) : m.method == 'MESSAGE' ? message(m) : [ 200, 'OK', [] ];
		e[0].send(ims.reply(m, r[0], r[1], r[2]), 0, from);
		r[3]?.();
	}
}
