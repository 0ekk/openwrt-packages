'use strict';
'require view';
'require rpc';
'require fs';
'require ui';
'require uqr';

const callStatus = rpc.declare({ object: 'luci.mitmproxy', method: 'status' });
const CA = '/etc/mitmproxy/mitmproxy-ca-cert.pem';

function download(name) {
	return fs.read_direct(CA, 'blob').then(blob => {
		const url = URL.createObjectURL(new Blob([ blob ], { type: 'application/x-x509-ca-cert' }));
		const a = E('a', { 'href': url, 'download': name });
		document.body.appendChild(a);
		a.click();
		a.remove();
		URL.revokeObjectURL(url);
	}).catch(() => ui.addNotification(null, E('p', [ _('There is no certificate yet: start a capture once.') ]), 'warning'));
}

return view.extend({
	load() {
		return callStatus();
	},

	render(s) {
		const conf = s.wireguard;
		const code = E('div', { 'style': 'max-width:20em;background:#fff;padding:.5em' });
		if (conf)
			code.innerHTML = uqr.renderSVG(conf, { pixelSize: 4 });

		return E([], [
			E('h2', [ _('Certificate and WireGuard') ]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', [ _('Trust the certificate') ]),
				E('p', [ _('HTTPS can only be read on devices that trust the certificate of this mitmproxy. It is made at the first capture and is different on every router. Remove it from the device when you no longer need it.') ]),
				E('ol', { 'style': 'list-style:decimal;margin-left:1.5em' }, [
					E('li', [ _('Add the device in Settings and start a capture.') ]),
					E('li', [ _('Open http://mitm.it on the device and install the certificate for its system. If Chrome warns that the site does not support a secure connection, choose "Continue to site".') ]),
					E('li', [ _('iPhone and iPad: also turn it on under Settings → General → About → Certificate Trust Settings.') ]),
					E('li', [ _('Press Clear on the Capture page, so that hosts which rejected the certificate before are tried again.') ])
				]),
				E('p', [ _('Most Android apps do not trust certificates that the user installs. Browsers do.') ]),
				E('button', { 'class': 'cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, () => download('mitmproxy-ca-cert.pem')) }, [ _('Download PEM') ]), ' ',
				E('button', { 'class': 'cbi-button', 'click': ui.createHandlerFn(this, () => download('mitmproxy-ca-cert.cer')) }, [ _('Download CER (Android, Windows)') ])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', [ _('WireGuard') ]),
				conf
					? E([], [
						E('p', [ _('Scan with the WireGuard app. The tunnel is for one device at a time and only works during a capture. Whoever has this code can use it: do not share it.') ]),
						code,
						E('details', [ E('summary', [ _('Show as text') ]), E('pre', [ conf ]) ])
					])
					: E('p', [ _('The QR code appears here during a capture, when WireGuard is enabled in Settings and has a public address.') ])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
