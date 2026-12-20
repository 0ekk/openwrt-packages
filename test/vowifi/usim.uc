// Lab USIM for fake-sms_tool: answers the AT+CGLA AUTHENTICATE in ARGV[0] with milenage.uc; 9862 for a wrong MAC.
import { authenticate } from 'milenage';

const apdu = match(ARGV[0], /"([0-9A-F]+)"/)[1];
const v = authenticate(hexdec(substr(apdu, 12, 32)), hexdec(substr(apdu, 46, 32)));
if (!v)
	print('+CGLA: 4,"9862"\n');
else {
	const d = uc('DB08' + hexenc(v.res) + '10' + hexenc(v.ck) + '10' + hexenc(v.ik) + '9000');
	print(sprintf('+CGLA: %d,"%s"\n', length(d), d));
}
