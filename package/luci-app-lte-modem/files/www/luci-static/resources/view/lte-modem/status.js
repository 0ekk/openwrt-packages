'use strict';
'require view';
'require rpc';
'require poll';
'require ui';
'require dom';

const callStatus = rpc.declare({ object: 'lte-modem', method: 'status' });
const callInfo = rpc.declare({ object: 'lte-modem', method: 'info' });
const callSetMode = rpc.declare({ object: 'lte-modem', method: 'set_mode', params: [ 'airplane' ] });
const callSetVowifi = rpc.declare({ object: 'lte-modem', method: 'set_vowifi', params: [ 'enabled' ] });

const STORAGE = { SM: _('SIM'), ME: _('modem') };
const RADIO = { NOCONN: _('idle'), CONNECT: _('connected'), SEARCH: _('searching'), LIMSRV: _('limited service') };

function unit(v, u) {
	return v == null ? null : (typeof v == 'number' ? Math.round(v * 10) / 10 : v) + ' ' + u;
}

function duration(s) {
	const d = Math.floor(s / 86400), h = Math.floor(s / 3600) % 24, m = Math.floor(s / 60) % 60;
	return (d ? d + 'd ' : '') + (d || h ? h + 'h ' : '') + m + 'm';
}

function tableRows(rows) {
	return rows.map(r => E('tr', { 'class': 'tr' }, [
		E('td', { 'class': 'td left', 'width': '33%' }, [ r[0] ]),
		E('td', { 'class': 'td left' }, [ r[1] != null && r[1] !== '' ? String(r[1]) : '-' ])
	]));
}

return view.extend({
	load() {
		return Promise.all([ callStatus(), callInfo() ]);
	},

	infoRows(n) {
		const st = n.sms_storage || {};
		return tableRows([
			[ _('Phone number'), n.number ],
			[ _('SMS centre'), n.smsc ],
			[ 'ICCID', n.iccid ],
			[ 'IMSI', n.imsi ],
			[ 'IMEI', n.imei ],
			[ _('Modem'), [ n.manufacturer, n.model ].filter(x => x).join(' ') + (n.firmware ? ', ' + _('firmware') + ' ' + n.firmware : '') ],
			[ _('SMS storage'), Object.keys(st).map(k => (STORAGE[k] || k) + ' ' + st[k].used + '/' + st[k].total).join(', ') ],
		]);
	},

	rows(s) {
		const sig = s.signal || {}, sv = s.serving || {}, i = s.interface || {}, vw = s.vowifi || {}, ims = vw.ims || {};
		const cell = s.cell || {};
		const rows = [
			[ _('Operating mode'), s.mode ],
			[ _('Operator'), sv.plmn_description ? sv.plmn_description + ' (' + sv.plmn_mcc + String(sv.plmn_mnc).padStart(2, '0') + ')' : null ],
			[ _('Registration'), sv.registration ? sv.registration + (sv.roaming ? ', ' + _('roaming') : '') : null ],
			[ _('Band'), s.band ? s.band + ' (' + s.access + ', ' + _('channel') + ' ' + s.channel + ')' : null ],
			[ _('Radio'), cell.state ? (RADIO[cell.state] || cell.state) +
				(cell.dl_mhz ? ', ' + _('%s MHz down, %s MHz up').format(cell.dl_mhz, cell.ul_mhz) : '') : null ],
			[ _('Cell'), cell.cell_id ? _('eNB %d, sector %d (ID %s), PCI %d, TAC %s').format(cell.enb, cell.sector, cell.cell_id, cell.pci, cell.tac) : null ],
			[ 'RSRP', unit(sig.rsrp, 'dBm') ],
			[ 'RSRQ', unit(sig.rsrq, 'dB') ],
			[ 'SINR', unit(sig.snr, 'dB') ],
			[ 'RSSI', unit(sig.rssi, 'dBm') ],
			[ _('Temperature'), unit(s.temperature, '°C') ],
			[ _('Interface') + ' ' + (i.name || ''), i.up ? _('up') + (i.uptime != null ? ' ' + _('for %s').format(duration(i.uptime)) : '') : _('down') ],
			[ 'IPv4', i.ipv4 ],
			[ 'IPv6', (i.ipv6 || []).join(', ') ],
			[ 'APN', i.apn ? i.apn + (i.pdptype ? ' (' + i.pdptype + ')' : '') : null ],
			[ _('Traffic'), i.rx_bytes != null ? _('%s received, %s sent').format('%1024.2mB'.format(i.rx_bytes), '%1024.2mB'.format(i.tx_bytes)) : null ],
			[ _('Default route'), s.default_route ],
		];
		if (vw.installed)
			rows.push(
				[ _('Wi-Fi calling (VoWiFi)'), vw.enabled ? _('tunnel') + ' ' + vw.state + ', IMS ' + (ims.state || '-') +
					(ims.error ? ' (' + ims.error + ')' : '') : _('off') ],
				[ _('IMS identities'), (ims.uris || []).join(', ') || null ]);
		return tableRows(rows);
	},

	render(data) {
		const s = data[0], n = data[1];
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
			E('h3', [ _('Modem and SIM') ]),
			E('table', { 'class': 'table' }, this.infoRows(n)),
			E('h3', [ _('Network') ]),
			table,
			E('div', { 'class': 'cbi-page-actions' }, [ btn, ' ', vwBtn ])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
