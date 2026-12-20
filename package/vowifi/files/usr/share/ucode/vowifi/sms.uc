// SMS over IP (3GPP TS 24.341): the RP layer (TS 24.011 7.3) carried in SIP MESSAGE, and the TPDUs inside it
// (TS 23.040). Values are binary strings; texts UTF-8. See docs/plans/2026-12-19-vowifi.md, phase 3.

// GSM 7-bit default alphabet (TS 23.038 6.2.1): code points of 0x00-0x1f, and the ones above that differ from ASCII
const LOW = [ 0x40, 0xa3, 0x24, 0xa5, 0xe8, 0xe9, 0xf9, 0xec, 0xf2, 0xc7, 0x0a, 0xd8, 0xf8, 0x0d, 0xc5, 0xe5, 0x394, 0x5f,
	0x3a6, 0x393, 0x39b, 0x3a9, 0x3a0, 0x3a8, 0x3a3, 0x398, 0x39e, 0xa0, 0xc6, 0xe6, 0xdf, 0xc9 ];
const HIGH = [ 0x24, 0x40, 0x5b, 0x5c, 0x5d, 0x5e, 0x5f, 0x60, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f ];
const HIGH_CP = [ 0xa4, 0xa1, 0xc4, 0xd6, 0xd1, 0xdc, 0xa7, 0xbf, 0xe4, 0xf6, 0xf1, 0xfc, 0xe0 ];
// the extension table after ESC
const EXT = [ 0x0a, 0x14, 0x28, 0x29, 0x2f, 0x3c, 0x3d, 0x3e, 0x40, 0x65 ];
const EXT_CP = [ 0x0c, 0x5e, 0x7b, 0x7d, 0x5c, 0x5b, 0x7e, 0x5d, 0x7c, 0x20ac ];

function utf8(cp) {
	if (cp < 0x80)
		return chr(cp);
	if (cp < 0x800)
		return chr(0xc0 | cp >> 6, 0x80 | cp & 63);
	if (cp < 0x10000)
		return chr(0xe0 | cp >> 12, 0x80 | cp >> 6 & 63, 0x80 | cp & 63);
	return chr(0xf0 | cp >> 18, 0x80 | cp >> 12 & 63, 0x80 | cp >> 6 & 63, 0x80 | cp & 63);
}

// n septets packed from the start of b, without the first skip ones (those holding a user data header)
function gsm7(b, n, skip) {
	let s = '', esc = false;
	for (let i = skip; i < n; i++) {
		const bit = i * 7, o = bit >> 3, sh = bit & 7;
		const v = ((ord(b, o) ?? 0) >> sh | (ord(b, o + 1) ?? 0) << (8 - sh)) & 0x7f;
		let k;
		if (esc) {
			esc = false;
			s += utf8((k = index(EXT, v)) >= 0 ? EXT_CP[k] : 0x20);
		}
		else if (v == 0x1b)
			esc = true;
		else
			s += utf8(v < 0x20 ? LOW[v] : (k = index(HIGH, v)) >= 0 ? HIGH_CP[k] : v);
	}
	return s;
}

// UTF-16BE (UCS-2 with surrogate pairs) to UTF-8
function ucs2(b) {
	let s = '';
	for (let i = 0; i + 1 < length(b); i += 2) {
		let c = ord(b, i) << 8 | ord(b, i + 1);
		if (c >= 0xd800 && c < 0xdc00 && i + 3 < length(b)) {
			c = 0x10000 + ((c - 0xd800) << 10 | ((ord(b, i + 2) << 8 | ord(b, i + 3)) - 0xdc00));
			i += 2;
		}
		s += utf8(c);
	}
	return s;
}

// semi-octet digits (TS 23.040 9.1.2.3), filler F dropped
function bcd(b, n) {
	let s = '';
	for (let i = 0; i < n; i++) {
		const d = (ord(b, i >> 1) >> (i & 1 ? 4 : 0)) & 15;
		if (d < 10)
			s += d;
		else if (d < 15)
			s += substr('*#abc', d - 10, 1);
	}
	return s;
}

// an address from its type octet and value: international numbers with +, alphanumeric senders decoded
function address(type, b, digits) {
	if ((type & 0x70) == 0x50)
		return gsm7(b, int(digits * 4 / 7), 0);
	return ((type & 0x70) == 0x10 ? '+' : '') + bcd(b, digits);
}

// type octet and semi-octets of a number, + for international
function encode_address(num) {
	let d = replace(num, /^\+/, '');
	if (length(d) % 2)
		d += 'F';
	let s = '';
	for (let i = 0; i < length(d); i += 2)
		s += substr(d, i + 1, 1) + substr(d, i, 1);
	return chr(substr(num, 0, 1) == '+' ? 0x91 : 0x81) + hexdec(s);
}

// service centre time stamp (TS 23.040 9.2.3.11): { text: "YYYY-MM-DD hh:mm:ss +hh:mm", epoch }
function timestamp(b) {
	const d = i => (ord(b, i) & 15) * 10 + (ord(b, i) >> 4);
	const tz = ((ord(b, 6) & 7) * 10 + (ord(b, 6) >> 4)) * 15, west = ord(b, 6) & 8;
	return {
		text: sprintf('20%02d-%02d-%02d %02d:%02d:%02d %s%02d:%02d', d(0), d(1), d(2), d(3), d(4), d(5), west ? '-' : '+',
			tz / 60, tz % 60),
		epoch: timegm({ year: 2000 + d(0), mon: d(1), mday: d(2), hour: d(3), min: d(4), sec: d(5) }) +
			(west ? tz : -tz) * 60,
	};
}

// SMS-DELIVER or SMS-SUBMIT: { submit, addr, text, time and epoch (DELIVER), concat: { ref, parts, part } }; null if
// malformed
function tpdu_decode(t) {
	const fo = ord(t, 0), submit = (fo & 3) == 1;
	let p = submit ? 2 : 1;
	const digits = ord(t, p), type = ord(t, p + 1);
	if (digits == null || type == null)
		return null;
	const addr = address(type, substr(t, p + 2, (digits + 1) >> 1), digits);
	p += 2 + ((digits + 1) >> 1);
	const dcs = ord(t, p + 1);
	p += 2;
	let ts;
	if (submit) {
		const vpf = fo >> 3 & 3;
		p += vpf == 2 ? 1 : vpf ? 7 : 0;
	}
	else {
		ts = timestamp(substr(t, p, 7));
		p += 7;
	}
	const udl = ord(t, p), ud = substr(t, p + 1);
	if (dcs == null || udl == null)
		return null;
	let hl = 0, concat;
	if (fo & 0x40) {
		hl = ord(ud, 0) + 1;
		for (let i = 1; i < hl; i += 2 + ord(ud, i + 1)) {
			const iei = ord(ud, i);
			if (iei == 0 || iei == 8) {
				const w = iei ? 2 : 1;
				concat = { ref: w == 2 ? ord(ud, i + 2) << 8 | ord(ud, i + 3) : ord(ud, i + 2),
					parts: ord(ud, i + 2 + w), part: ord(ud, i + 3 + w) };
			}
		}
	}
	// alphabet (TS 23.038 4): 0 GSM 7-bit, 1 8-bit data, 2 UCS-2
	const alpha = dcs < 0x80 ? (dcs & 0x20 ? -1 : dcs >> 2 & 3) : dcs >= 0xf0 ? (dcs & 4 ? 1 : 0) :
		dcs >= 0xe0 ? 2 : dcs >= 0xc0 ? 0 : -1;
	const text = alpha == 0 ? gsm7(ud, udl, int((hl * 8 + 6) / 7)) : alpha == 2 ? ucs2(substr(ud, hl, udl - hl)) :
		'[data ' + hexenc(substr(ud, hl, udl - hl)) + ']';
	return { submit, addr, text, time: ts?.text, epoch: ts?.epoch, concat };
}

// RP messages; to_ms: network to mobile station
function rp_data(to_ms, mr, smsc, tpdu) {
	const a = encode_address(smsc);
	return (to_ms ? chr(1, mr, length(a)) + a + chr(0) : chr(0, mr, 0, length(a)) + a) + chr(length(tpdu)) + tpdu;
}

// RP-ACK with an empty SMS-DELIVER-REPORT or SMS-SUBMIT-REPORT
function rp_ack(to_ms, mr) {
	return chr(to_ms ? 3 : 2, mr, 0x41, 2, to_ms ? 1 : 0, 0);
}

function rp_error(to_ms, mr, cause) {
	return chr(to_ms ? 5 : 4, mr, 1, cause);
}

// { type: data | ack | error, to_ms, mr, smsc (data), tpdu (data), cause (error) }; null if malformed
function rp_parse(b) {
	const mti = ord(b, 0) & 7, mr = ord(b, 1);
	if (mr == null)
		return null;
	const to_ms = (mti & 1) == 1;
	if (mti == 2 || mti == 3)
		return { type: 'ack', to_ms, mr };
	if (mti == 4 || mti == 5)
		return { type: 'error', to_ms, mr, cause: (ord(b, 3) ?? 0) & 0x7f };
	if (mti > 1)
		return null;
	let p = 2;
	const oa = substr(b, p + 1, ord(b, p));
	p += 1 + ord(b, p);
	const da = substr(b, p + 1, ord(b, p) ?? 0);
	p += 1 + (ord(b, p) ?? 0);
	const sc = to_ms ? oa : da, udl = ord(b, p);
	if (udl == null || length(sc) < 1)
		return null;
	return { type: 'data', to_ms, mr, smsc: address(ord(sc, 0), substr(sc, 1), (length(sc) - 1) * 2),
		tpdu: substr(b, p + 1, udl) };
}

export { tpdu_decode, rp_data, rp_ack, rp_error, rp_parse, encode_address };
