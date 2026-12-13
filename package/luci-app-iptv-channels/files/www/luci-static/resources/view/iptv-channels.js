'use strict';
'require view';
'require form';
'require fs';
'require uci';
'require ui';
'require poll';

function statusText(result) {
	if (!result)
		return _('No update recorded since boot');
	var text = result.state === 'running' ? _('Updating') :
		result.state === 'ok' ? _('Updated') : _('Update failed. Check the source and format.');
	if (result.success)
		text += ' · ' + _('Last success') + ' ' + new Date(result.success * 1000).toLocaleString() +
			' · ' + (result.count === 1 ? _('1 entry') : _('%d entries').format(result.count));
	return text;
}

function sourceValid(section, value) {
	if (!value || /^https?:\/\/[^\s/@]+(?:\/\S*)?$/.test(value) ||
	    (/^\/etc\/iptv-channels\/input\/\S+$/.test(value) && !value.split('/').includes('..')))
		return true;
	return _('Use an HTTP(S) URL or a file under /etc/iptv-channels/input/.');
}

return view.extend({
	load: function() {
		return uci.load('iptv-channels');
	},

	render: function() {
		var m = new form.Map('iptv-channels', _('IPTV Channels'),
			_('Publish a trusted subscription to the local rtp2httpd playlist. Apply your settings before updating.'));
		var s = m.section(form.NamedSection, 'feeds', 'feeds', _('Sources'));
		var o = s.option(form.ListValue, 'format', _('Channel format'));
		o.value('m3u', _('Extended M3U'));
		o.value('sc', _('Sichuan channel export'));
		o.default = 'm3u';
		o = s.option(form.Value, 'channels', _('Channel source'));
		o.placeholder = '/etc/iptv-channels/input/channels.m3u';
		o.password = true;
		o.rmempty = false;
		o.validate = sourceValid;
		o = s.option(form.Value, 'guide', _('Programme guide'),
			_('Optional XMLTV source. For Sichuan exports, use {id} in the path to each channel schedule.'));
		o.password = true;
		o.validate = function(section, value) {
			if (value && value.includes('{id}') && s.getOption('format').formvalue(section) !== 'sc')
				return _('Per-channel guides require a Sichuan channel export.');
			return sourceValid(section, value);
		};
		o = s.option(form.Value, 'proxy', _('Proxy origin for Sichuan exports'));
		o.depends('format', 'sc');
		o.default = 'http://127.0.0.1:5140';
		o.rmempty = false;
		o.validate = function(section, value) {
			return /^https?:\/\/[^/\s"?#@]+\/?$/.test(value) || _('Enter a proxy URL without a path.');
		};
		o = s.option(form.Flag, 'enabled', _('Scheduled updates'));
		o.rmempty = false;
		for (var key of ['channel_hours', 'guide_hours']) {
			o = s.option(form.ListValue, key, key === 'channel_hours' ? _('Channel interval') : _('Guide interval'));
			o.depends('enabled', '1');
			o.retain = true;
			o.default = key === 'channel_hours' ? '4' : '12';
			for (var hours of [1, 2, 3, 4, 6, 8, 12, 24])
				o.value(String(hours), hours === 1 ? _('Every hour') : _('Every %d hours').format(hours));
		}

		var channels = E('span'), guide = E('span');
		function status() {
			return L.resolveDefault(fs.read('/var/run/iptv-channels/status.json'), '{}').then(function(data) {
				var state = JSON.parse(data || '{}');
				channels.textContent = statusText(state.channels);
				guide.textContent = statusText(state.guide);
			});
		}
		o = s.option(form.Button, '_refresh', _('Manual update'));
		o.inputtitle = _('Update saved sources');
		o.inputstyle = 'apply';
		o.onclick = function() {
			return fs.exec('/etc/init.d/iptv-channels', ['refresh']).then(function(result) {
				if (result.code !== 0)
					throw new Error(_('Unable to start update'));
				ui.addNotification(null, E('p', _('Update requested. An active update will finish first.')), 'info');
			});
		};
		poll.add(status, 5);
		return Promise.all([m.render(), status()]).then(function(result) {
			return E('div', [result[0], E('h3', _('Update status')),
				E('p', [E('strong', _('Channels') + ' '), channels]),
				E('p', [E('strong', _('Programme guide') + ' '), guide])]);
		});
	}
});
