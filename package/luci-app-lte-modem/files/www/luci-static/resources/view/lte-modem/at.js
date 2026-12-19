'use strict';
'require view';
'require rpc';
'require ui';

const callAt = rpc.declare({ object: 'lte-modem', method: 'at', params: [ 'command' ] });

return view.extend({
	render() {
		const cmd = E('input', { 'class': 'cbi-input-text', 'style': 'width:100%', 'placeholder': 'AT+QENG="servingcell"' });
		const out = E('pre', { 'style': 'white-space:pre-wrap' });
		const run = ui.createHandlerFn(this, () => callAt(cmd.value.trim()).then(r => {
			out.textContent = r.error ? r.error : r.output;
		}));
		cmd.addEventListener('keydown', ev => {
			if (ev.key == 'Enter')
				run(ev);
		});

		return E([], [
			E('h2', [ _('AT Commands') ]),
			E('p', [ _('Commands go to the AT port as they are. Some change the modem for good, for example its USB mode.') ]),
			E('div', { 'class': 'cbi-section' }, [
				E('p', [ cmd ]),
				E('div', { 'class': 'right' }, [ E('button', { 'class': 'cbi-button cbi-button-action', 'click': run }, [ _('Send') ]) ]),
				out
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
