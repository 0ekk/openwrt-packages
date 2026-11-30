'use strict';
'require form';
'require view';
'require tools.widgets as widgets';

return view.extend({
	render() {
		let m, s, o;

		m = new form.Map('natmap_bot', _('NATMap Telegram Bot'),
			_('Lists, adds, changes and deletes NATMap items from Telegram, and reports new public addresses. ' +
				'Whoever controls the bot can open ports into the LAN: keep the token secret.'));

		s = m.section(form.NamedSection, 'main', 'bot');
		s.addremove = false;

		o = s.option(form.Flag, 'enable', _('Enable'));
		o.rmempty = false;

		o = s.option(form.Value, 'token', _('Bot token'), _('From @BotFather.'));
		o.password = true;
		o.rmempty = false;
		o.validate = function(section_id, value) {
			return (!value || /^[0-9]+:[A-Za-z0-9_-]+$/.test(value)) ? true : _('Expecting: %s').format('123456:ABC-DEF');
		};

		o = s.option(form.DynamicList, 'user', _('Allowed users'),
			_('Telegram user IDs. To find yours, message the bot: the ID of a user that is not allowed goes to the system log.'));
		o.datatype = 'uinteger';

		o = s.option(widgets.NetworkSelect, 'network', _('Target networks'),
			_('Ports can only be forwarded to hosts in these networks, never to the router itself.'));
		o.multiple = true;
		o.nocreate = true;
		o.default = 'lan';

		o = s.option(form.DynamicList, 'deny', _('Denied targets'),
			_('Hosts in these networks that must not be forwarded to.'));
		o.datatype = 'ip4addr("nomask")';

		o = s.option(form.Flag, 'notify', _('Report new public addresses'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'api_url', _('API URL'));
		o.placeholder = 'https://api.telegram.org';
		o.validate = function(section_id, value) {
			return (!value || /^https?:\/\/[^\s\/]+/.test(value)) ? true : _('Expecting: %s').format('https://api.telegram.org');
		};

		return m.render();
	}
});
