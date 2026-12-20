'use strict';
'require view';
'require form';
'require tools.widgets as widgets';

return view.extend({
	render() {
		const m = new form.Map('lte-modem', _('LTE Modem'));
		let s, o;

		s = m.section(form.NamedSection, 'telegram', 'telegram', _('Telegram bot'),
			_('Pushes new SMS and WAN changes and answers /status, /ip, /sms, /read, /send, /del, /airplane and /vowifi. Only the chats listed here get messages or answers.'));
		s.option(form.Flag, 'enabled', _('Enable'));
		o = s.option(form.Value, 'token', _('Bot token'), _('From @BotFather.'));
		o.password = true;
		o.validate = (id, v) => !v || /^[0-9]+:[A-Za-z0-9_-]+$/.test(v) || _('Expected digits, a colon and letters');
		o = s.option(form.DynamicList, 'chat_id', _('Allowed chat IDs'),
			_('To find a chat ID, send the bot any message: the system log then shows "lte-modem: ignoring chat" and the ID.'));
		o.datatype = 'integer';
		o = s.option(form.Value, 'sms_interval', _('SMS check interval'), _('Seconds, at least 10.'));
		o.datatype = 'min(10)';
		o.placeholder = '30';
		o = s.option(form.Flag, 'notify_wan', _('WAN notices'), _('A message when the main WAN or the LTE interface goes up or down.'));
		o.default = '1';
		o = s.option(widgets.NetworkSelect, 'wan_interface', _('Main WAN interface'));
		o.default = 'wan';

		s = m.section(form.NamedSection, 'modem', 'modem', _('Modem'));
		o = s.option(form.Value, 'device', _('QMI device'));
		o.placeholder = '/dev/cdc-wdm0';
		o = s.option(form.Value, 'at_port', _('AT port'));
		o.placeholder = '/dev/ttyUSB2';
		o = s.option(widgets.NetworkSelect, 'interface', _('LTE interface'));
		o.default = 'wwan';
		o = s.option(form.MultiValue, 'storage', _('SMS storage'));
		o.value('ME', _('Modem (ME)'));
		o.value('SM', _('SIM (SM)'));

		return m.render();
	}
});
