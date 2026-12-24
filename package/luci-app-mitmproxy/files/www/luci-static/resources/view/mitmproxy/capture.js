'use strict';
'require view';
'require rpc';
'require poll';
'require ui';
'require dom';

const callStatus = rpc.declare({ object: 'luci.mitmproxy', method: 'status' });
const callStart = rpc.declare({ object: 'luci.mitmproxy', method: 'start' });
const callStop = rpc.declare({ object: 'luci.mitmproxy', method: 'stop' });
const callClear = rpc.declare({ object: 'luci.mitmproxy', method: 'clear' });
const callShutdown = rpc.declare({ object: 'luci.mitmproxy', method: 'shutdown' });

function webUrl(s) {
	const tls = window.location.protocol == 'https:';
	const port = tls ? s.web_tls_port : s.web_port;
	return s.token && port
		? '%s//%s:%d/?token=%s'.format(window.location.protocol, window.location.hostname, port, s.token) : null;
}

function describe(s) {
	if (!s.running)
		return [ E('strong', [ _('Not running') ]) ];
	if (!s.token)
		return [ E('strong', { 'class': 'spinning' }, [ _('Starting') ]) ];
	const parts = [
		E('strong', [ s.capture ? _('Capturing') : _('Capture stopped') ]),
		_('%d records').format(s.flows),
		_('%d active client addresses').format(s.clients),
		_('Memory: %1024.0mB').format(s.rss)
	];
	if (s.capture)
		parts.push(s.left == null ? _('No time limit') : _('Stops in %t').format(s.left));
	return parts.map(p => E('span', { 'style': 'margin-right:1.5em' }, [ p ]));
}

return view.extend({
	load() {
		return callStatus();
	},

	render(status) {
		const line = E('div', { 'style': 'flex:1 1 auto' });
		const notes = E('div');
		const frame = E('div');
		const toggle = E('button', { 'class': 'cbi-button cbi-button-action important' });
		const clear = E('button', { 'class': 'cbi-button', 'title': _('Remove all records and try the bypassed hosts again') }, [ _('Clear') ]);
		const open = E('button', { 'class': 'cbi-button' }, [ _('Open in new window') ]);
		const shutdown = E('button', { 'class': 'cbi-button', 'title': _('End mitmproxy and free its memory') }, [ _('Shut down') ]);
		let url = null, current = {};

		const update = s => {
			current = s;
			dom.content(line, describe(s));
			toggle.textContent = s.capture ? _('Stop capture') : _('Start capture');
			toggle.disabled = !!(s.running && !s.token);
			const next = webUrl(s);
			clear.disabled = open.disabled = !next;
			shutdown.disabled = !s.running;

			const list = (s.errors || []).map(e => E('div', { 'class': 'alert-message warning' }, [ e ]));
			if ((s.bypassed || []).length)
				list.push(E('details', { 'style': 'margin:.5em 0' }, [
					E('summary', [ _('Not decrypted because the client rejected the certificate: %d').format(s.bypassed.length) ]),
					E('p', [ _('Apps with a pinned certificate do this. If it happens for every host, the client does not trust the mitmproxy certificate yet: see the Certificate page, then press Clear.') ]),
					E('ul', s.bypassed.map(b => E('li', [ b.host + ' (' + b.client + ')' ])))
				]));
			// Do not close the opened list at every update.
			const old = notes.querySelector('details'), now = list[list.length - 1];
			if (old && old.open && now && now.tagName == 'DETAILS')
				now.open = true;
			dom.content(notes, list);

			// A new token means a new process: only then load the frame again.
			if (next !== url) {
				url = next;
				dom.content(frame, url ? [
					E('iframe', { 'src': url, 'style': 'width:100%;height:calc(100vh - 14em);min-height:30em;border:1px solid #ccc;border-radius:3px;background:#fff' }),
					window.location.protocol == 'https:'
						? E('p', { 'class': 'cbi-section-descr' }, [ _('If the frame stays empty, open it in a new window once and accept the certificate.') ]) : ''
				] : []);
			}
		};
		const refresh = () => callStatus().then(update);
		const run = call => ui.createHandlerFn(this, () => call().then(r => {
			if (r && r.error)
				ui.addNotification(null, E('p', [ _(r.error) ]), 'warning');
			return refresh();
		}));

		toggle.addEventListener('click', run(() => current.capture ? callStop() : callStart()));
		clear.addEventListener('click', run(callClear));
		shutdown.addEventListener('click', run(callShutdown));
		open.addEventListener('click', () => window.open(url, '_blank'));

		update(status);
		poll.add(refresh, 3);

		return E([], [
			E('h2', [ _('mitmproxy') ]),
			E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:.5em;align-items:center;margin-bottom:1em' },
				[ line, toggle, clear, open, shutdown ]),
			notes,
			frame
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
