'use strict';
'require view';
'require rpc';
'require ui';
'require dom';

const callList = rpc.declare({ object: 'lte-modem', method: 'sms_list' });
const callSend = rpc.declare({ object: 'lte-modem', method: 'sms_send', params: [ 'number', 'text' ] });
const callDelete = rpc.declare({ object: 'lte-modem', method: 'sms_delete', params: [ 'id' ] });

function notify(r, ok) {
	if (r.error)
		ui.addNotification(null, E('p', [ r.error ]), 'error');
	else if (ok)
		ui.addNotification(null, E('p', [ ok ]), 'info');
	return r;
}

return view.extend({
	load() {
		return callList();
	},

	render(list) {
		const table = E('table', { 'class': 'table' });

		const fill = r => {
			const rows = (r.messages || []).map(m => E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', 'style': 'white-space:nowrap' }, [ m.timestamp ]),
				E('td', { 'class': 'td' }, [ m.sender ]),
				E('td', { 'class': 'td', 'style': 'white-space:pre-wrap' }, [ m.text + (m.complete ? '' : ' ' + _('(incomplete)')) ]),
				E('td', { 'class': 'td' }, [
					E('button', {
						'class': 'cbi-button cbi-button-remove',
						'click': ui.createHandlerFn(this, () => callDelete(m.id).then(notify).then(refresh))
					}, [ _('Delete') ])
				])
			]));
			dom.content(table, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, [ _('Time') ]),
					E('th', { 'class': 'th' }, [ _('Sender') ]),
					E('th', { 'class': 'th' }, [ _('Message') ]),
					E('th', { 'class': 'th' })
				])
			].concat(rows.length ? rows : [
				E('tr', { 'class': 'tr placeholder' }, [ E('td', { 'class': 'td' }, [ r.error || _('No messages') ]) ])
			]));
		};
		const refresh = () => callList().then(fill);

		const number = E('input', { 'class': 'cbi-input-text', 'type': 'tel', 'placeholder': _('Phone number') });
		const text = E('textarea', { 'class': 'cbi-input-textarea', 'rows': 4, 'style': 'width:100%', 'maxlength': 670 });
		const send = E('button', {
			'class': 'cbi-button cbi-button-action',
			'click': ui.createHandlerFn(this, () => callSend(number.value.trim(), text.value).then(r => {
				if (!notify(r, _('Sent') + ' (' + r.parts + ')').error)
					text.value = '';
			}))
		}, [ _('Send') ]);

		fill(list);

		return E([], [
			E('h2', [ _('SMS') ]),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'cbi-button', 'click': ui.createHandlerFn(this, refresh) }, [ _('Refresh') ])
				]),
				table
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', [ _('New message') ]),
				E('p', [ number ]),
				E('p', [ text ]),
				E('div', { 'class': 'right' }, [ send ])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
