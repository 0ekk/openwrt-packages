'use strict';
'require view';
'require rpc';
'require fs';
'require ui';
'require dom';

const callFiles = rpc.declare({ object: 'luci.mitmproxy', method: 'files', expect: { files: [] } });
const callRemove = rpc.declare({ object: 'luci.mitmproxy', method: 'remove', params: [ 'name' ] });
const DIR = '/tmp/mitmproxy-captures/';

return view.extend({
	load() {
		return callFiles();
	},

	render(files) {
		const table = E('table', { 'class': 'table' });

		const update = files => dom.content(table, [
			E('tr', { 'class': 'tr table-titles' }, [ _('File'), _('Time'), _('Size'), '' ].map(t => E('th', { 'class': 'th' }, [ t ]))),
			...files.map(f => E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, [ f.name ]),
				E('td', { 'class': 'td' }, [ new Date(f.mtime * 1000).toLocaleString() ]),
				E('td', { 'class': 'td' }, [ '%1024.1mB'.format(f.size) ]),
				E('td', { 'class': 'td cbi-section-actions' }, [ E('div', [
					E('button', { 'class': 'cbi-button cbi-button-action', 'click': ui.createHandlerFn(this, () => this.download(f.name)) }, [ _('Download') ]), ' ',
					E('button', { 'class': 'cbi-button cbi-button-remove', 'click': ui.createHandlerFn(this, () =>
						callRemove(f.name).then(callFiles).then(update)) }, [ _('Delete') ])
				]) ])
			])),
			files.length ? '' : E('tr', { 'class': 'tr placeholder' }, [ E('td', { 'class': 'td' }, [ _('No saved captures.') ]) ])
		]);
		update(files);

		return E([], [
			E('h2', [ _('Saved captures') ]),
			E('p', [ _('Written when a capture stops. At most ten files are kept, in memory only: they are gone after a restart. They can contain passwords and session cookies.') ]),
			E('p', [ _('Open a .flows file with File → Open in mitmproxy, and a .har file in the network tools of a browser.') ]),
			table
		]);
	},

	download(name) {
		return fs.read_direct(DIR + name, 'blob').then(blob => {
			const url = URL.createObjectURL(blob);
			const a = E('a', { 'href': url, 'download': name });
			document.body.appendChild(a);
			a.click();
			a.remove();
			URL.revokeObjectURL(url);
		}).catch(e => ui.addNotification(null, E('p', [ e.message ]), 'error'));
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
