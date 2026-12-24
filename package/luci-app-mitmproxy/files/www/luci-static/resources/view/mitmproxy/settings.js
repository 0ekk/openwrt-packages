'use strict';
'require view';
'require form';
'require network';

return view.extend({
	load() {
		return network.getHostHints();
	},

	render(hosts) {
		const m = new form.Map('mitmproxy', _('mitmproxy'),
			_('Changes apply to a running capture at once, except the ports of the web interface.'));
		let s, o;

		s = m.section(form.NamedSection, 'main', 'mitmproxy');
		s.tab('capture', _('Capture'));
		s.tab('scope', _('Decryption'));
		s.tab('advanced', _('Advanced'));

		o = s.taboption('capture', form.DynamicList, 'device', _('Devices'),
			_('Only these devices are captured, over IPv4 and IPv6. A phone with a private Wi-Fi address has another MAC address in every network.'));
		o.datatype = 'macaddr';
		hosts.getMACHints(false).forEach(h => o.value(h[0], '%s (%s)'.format(h[0], h[1])));
		o = s.taboption('capture', form.Value, 'auto_stop', _('Stop after'), _('Minutes, 0 means no limit.'));
		o.datatype = 'uinteger';
		o.placeholder = '60';
		o = s.taboption('capture', form.ListValue, 'save', _('Save when the capture stops'),
			_('Files are kept in memory: download them from the Saved captures page before the router restarts.'));
		o.value('flows', _('mitmproxy file (opens again in mitmproxy)'));
		o.value('har', _('HAR file (opens in browsers and other tools)'));
		o.value('none', _('Do not save'));

		o = s.taboption('scope', form.DynamicList, 'allow_host', _('Only these domains'),
			_('With their subdomains. Everything else passes through unread. Empty: decrypt all domains.'));
		o.datatype = 'or(hostname,ipaddr)';
		o = s.taboption('scope', form.DynamicList, 'ignore_host', _('Never these domains'), _('With their subdomains, for example a bank.'));
		o.datatype = 'or(hostname,ipaddr)';
		o = s.taboption('scope', form.Flag, 'auto_bypass', _('Bypass hosts that reject the certificate'),
			_('When a device rejects the certificate for a host twice, its connections to that host pass through unread, so that the app keeps working.'));
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('advanced', form.DynamicList, 'port', _('TCP ports'), _('Destination ports that are captured. UDP port 443 (QUIC) is always blocked for the devices, so that apps use TCP.'));
		o.datatype = 'port';
		o.placeholder = '443';
		o = s.taboption('advanced', form.Value, 'max_flows', _('Most records'), _('The oldest records are dropped first.'));
		o.datatype = 'range(10,100000)';
		o.placeholder = '2000';
		o = s.taboption('advanced', form.Value, 'max_memory', _('Memory for records'), _('MB, for the recorded contents. The program itself needs about 90 MB more. Bodies over 5 MB are never recorded.'));
		o.datatype = 'range(10,10000)';
		o.placeholder = '100';
		o = s.taboption('advanced', form.Value, 'proxy_port', _('Proxy port'));
		o.datatype = 'port';
		o.placeholder = '18080';
		o = s.taboption('advanced', form.Value, 'web_port', _('Web interface port (HTTP)'));
		o.datatype = 'port';
		o.placeholder = '18081';
		o = s.taboption('advanced', form.Value, 'web_tls_port', _('Web interface port (HTTPS)'), _("Uses LuCI's certificate."));
		o.datatype = 'port';
		o.placeholder = '18082';

		s = m.section(form.NamedSection, 'wireguard', 'wireguard', _('WireGuard'),
			_('Captures a phone outside the home network: all its traffic goes through mitmproxy while its WireGuard tunnel is on. The Certificate page shows the QR code during a capture.'));
		o = s.option(form.Flag, 'enabled', _('Enable'), _('Opens the UDP port on all interfaces, only during a capture.'));
		o = s.option(form.Value, 'port', _('UDP port'));
		o.datatype = 'port';
		o.placeholder = '51830';
		o = s.option(form.Value, 'endpoint', _('Public address'),
			_('The name or address of this router as the phone reaches it, with :port when that differs. Behind carrier-grade NAT only IPv6 or a mapped port works.'));
		o.placeholder = 'router.example.com';
		o.validate = (id, v) => !v || /^[A-Za-z0-9.:\[\]-]+$/.test(v) || _('Expected a host name or an IP address');

		return m.render();
	}
});
