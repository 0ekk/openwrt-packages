'use strict';
'require view';
'require rpc';
'require poll';
'require ui';
'require dom';

const callStatus = rpc.declare({ object: 'lte-modem', method: 'status' });
const callSetMode = rpc.declare({ object: 'lte-modem', method: 'set_mode', params: [ 'airplane' ] });
const callSetVowifi = rpc.declare({ object: 'lte-modem', method: 'set_vowifi', params: [ 'enabled' ] });

function unit(v, u) {
	return v == null ? null : (typeof v == 'number' ? Math.round(v * 10) / 10 : v) + ' ' + u;
}

return view.extend({
	load() {
		return callStatus();
	},

	rows(s) {
		const sig = s.signal || {}, sv = s.serving || {}, i = s.interface || {}, vw = s.vowifi || {}, ims = vw.ims || {};
		const rows = [
			[ _('Operating mode'), s.mode ],
			[ _('Operator'), sv.plmn_description ? sv.plmn_description + ' (' + sv.plmn_mcc + String(sv.plmn_mnc).padStart(2, '0') + ')' : null ],
			[ _('Registration'), sv.registration ? sv.registration + (sv.roaming ? ', ' + _('roaming') : '') : null ],
			[ _('Band'), s.band ? s.band + ' (' + s.access + ', ' + _('channel') + ' ' + s.channel + ')' : null ],
			[ 'RSRP', unit(sig.rsrp, 'dBm') ],
			[ 'RSRQ', unit(sig.rsrq, 'dB') ],
			[ 'SINR', unit(sig.snr, 'dB') ],
			[ 'RSSI', unit(sig.rssi, 'dBm') ],
			[ _('Interface') + ' ' + (i.name || ''), i.up ? _('up') + (i.ipv4 ? ', ' + i.ipv4 : '') : _('down') ],
			[ _('Default route'), s.default_route ],
		];
		if (vw.installed)
			rows.push(
				[ _('Wi-Fi calling (VoWiFi)'), vw.enabled ? _('tunnel') + ' ' + vw.state + ', IMS ' + (ims.state || '-') +
					(ims.error ? ' (' + ims.error + ')' : '') : _('off') ],
				[ _('IMS identities'), (ims.uris || []).join(', ') || null ]);
		return rows.map(r => E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td left', 'width': '33%' }, [ r[0] ]),
			E('td', { 'class': 'td left' }, [ r[1] != null ? String(r[1]) : '-' ])
		]));
	},

	render(s) {
		const table = E('table', { 'class': 'table' });
		const btn = E('button', { 'class': 'cbi-button cbi-button-action' });
		const vwBtn = E('button', { 'class': 'cbi-button cbi-button-action' });
		let airplane = false, vowifi = null;

		const update = s => {
			dom.content(table, this.rows(s));
			airplane = s.mode != null && s.mode != 'online';
			btn.textContent = airplane ? _('Turn airplane mode off') : _('Turn airplane mode on');
			vowifi = s.vowifi && s.vowifi.installed ? s.vowifi.enabled : null;
			vwBtn.style.display = vowifi == null ? 'none' : '';
			vwBtn.textContent = vowifi ? _('Turn Wi-Fi calling off') : _('Turn Wi-Fi calling on');
		};

		vwBtn.addEventListener('click', ui.createHandlerFn(this, () => callSetVowifi(!vowifi).then(r => {
			if (r.error)
				ui.addNotification(null, E('p', [ r.error ]), 'error');
			return callStatus().then(update);
		})));

		btn.addEventListener('click', ui.createHandlerFn(this, () => {
			if (!airplane && !confirm(_('The LTE link stays down until airplane mode is turned off again. Continue?')))
				return;
			return callSetMode(!airplane).then(r => {
				if (r.error)
					ui.addNotification(null, E('p', [ r.error ]), 'error');
				return callStatus().then(update);
			});
		}));

		update(s);
		poll.add(() => callStatus().then(update), 10);

		return E([], [
			E('h2', [ _('LTE Modem') ]),
			table,
			E('div', { 'class': 'cbi-page-actions' }, [ btn, ' ', vwBtn ])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
