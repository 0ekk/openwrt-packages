// Milenage (3GPP TS 35.206) with the K and OPc of TS 35.208 test set 1, for the lab USIM (usim.uc) and the lab
// P-CSCF (pcscf.uc); AES by the openssl command. Values are binary strings.
import { popen, writefile, readlink } from 'fs';

const K = '465B5CE8B199B49FAA5F0A2EE238A6BC', OPC = hexdec('CD63CB71954A9F4E48A5994E37A02BAF');
const TMP = '/tmp/milenage.' + readlink('/proc/self');

function xor(a, b) {
	let r = '';
	for (let i = 0; i < length(a); i++)
		r += chr(ord(a, i) ^ ord(b, i));
	return r;
}

function aes(x) {
	writefile(TMP, x);
	const p = popen('openssl enc -aes-128-ecb -nopad -K ' + K + ' -in ' + TMP);
	const r = p.read('all');
	p.close();
	return r;
}

const rot = (x, n) => substr(x, n) + substr(x, 0, n);
const c = n => hexdec(sprintf('%032X', n));

// f2 to f5 for RAND: { temp, res, ck, ik, ak }
function f2345(rand) {
	const temp = aes(xor(rand, OPC));
	const out = (r, n) => xor(aes(xor(rot(xor(temp, OPC), r), c(n))), OPC);
	const o2 = out(0, 1);
	return { temp, res: substr(o2, 8, 8), ak: substr(o2, 0, 6), ck: out(4, 2), ik: out(8, 4) };
}

// f1: MAC-A for SQN and AMF
function f1(v, sqn, amf) {
	return substr(xor(aes(xor(v.temp, rot(xor(sqn + amf + sqn + amf, OPC), 8))), OPC), 0, 8);
}

// The network side: AUTN, XRES, CK and IK for RAND and SQN
function vector(rand, sqn) {
	const v = f2345(rand), amf = hexdec('8000');
	return { autn: xor(sqn, v.ak) + amf + f1(v, sqn, amf), xres: v.res, ck: v.ck, ik: v.ik };
}

// The USIM side: { res, ck, ik } when the MAC in AUTN is right, else null. The sequence number is not checked.
function authenticate(rand, autn) {
	const v = f2345(rand);
	return f1(v, xor(substr(autn, 0, 6), v.ak), substr(autn, 6, 2)) == substr(autn, 8, 8) ? v : null;
}

export { vector, authenticate };
