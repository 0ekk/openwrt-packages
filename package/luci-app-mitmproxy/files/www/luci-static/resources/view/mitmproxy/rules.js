'use strict';
'require view';
'require form';
'require uci';

const TYPES = {
	block: _('Block'),
	header: _('Change a header'),
	body: _('Change the body'),
	map_remote: _('Send to another URL'),
	map_local: _('Answer with a local file')
};

function summary(r) {
	switch (r.type) {
	case 'block': return _('Status %s').format(r.status || 403);
	case 'header': return r.value ? r.header + ': ' + r.value : _('Remove %s').format(r.header);
	case 'body': return r.regex + ' → ' + (r.value || '');
	case 'map_remote': return r.url + ' → ' + r.target;
	case 'map_local': return r.url + ' → ' + r.file;
	}
	return '-';
}

return view.extend({
	render() {
		const m = new form.Map('mitmproxy', _('mitmproxy rules'),
			_('They change the traffic of the captured devices. The rules set in the Options menu of mitmweb are lost when it ends, these stay.'));
		const s = m.section(form.GridSection, 'rule');
		let o;

		s.addremove = true;
		s.anonymous = true;
		s.sortable = true;
		s.nodescriptions = true;
		s.modaltitle = _('Rule');

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.default = '1';
		o.rmempty = false;
		o.editable = true;
		o = s.option(form.Value, 'name', _('Name'));
		o = s.option(form.ListValue, 'type', _('Action'));
		Object.keys(TYPES).forEach(t => o.value(t, TYPES[t]));
		o.textvalue = id => TYPES[uci.get('mitmproxy', id, 'type')];
		o = s.option(form.Value, 'filter', _('Filter'),
			_('A <a href="%s" target="_blank" rel="noreferrer">mitmproxy filter</a>, for example <code>~d example.com &amp; ~m POST</code>. Empty: all requests and responses.')
				.format('https://docs.mitmproxy.org/stable/concepts/filters/'));
		o.validate = function(id, v) {
			return !!v || this.section.formvalue(id, 'type') != 'block' || _('A block rule needs a filter');
		};
		o = s.option(form.DummyValue, '_summary', _('Change'));
		o.modalonly = false;
		o.textvalue = id => summary(uci.get('mitmproxy', id));

		const field = (type, name, title, descr) => {
			const f = s.option(form.Value, name, title, descr);
			f.modalonly = true;
			[].concat(type).forEach(t => f.depends('type', t));
			return f;
		};
		o = field('block', 'status', _('Status code'), _('444 closes the connection without an answer.'));
		o.datatype = 'range(100,599)';
		o.default = '403';
		o.rmempty = false;
		o = field('header', 'header', _('Header'));
		o.rmempty = false;
		o = field('body', 'regex', _('Search for'), _('A regular expression.'));
		o.rmempty = false;
		o = field([ 'header', 'body' ], 'value', _('New value'), _('Empty removes the header or the text. @/path/file takes it from a file on the router.'));
		o = field([ 'map_remote', 'map_local' ], 'url', _('URL'), _('A regular expression for the full URL, for example <code>^https://example\\.com/api/</code>.'));
		o.rmempty = false;
		o = field('map_remote', 'target', _('Replace it with'), _('Takes the place of the matched part of the URL.'));
		o.rmempty = false;
		o = field('map_local', 'file', _('File or directory'), _('On the router. In a directory, the rest of the URL names the file.'));
		o.datatype = 'file';
		o.rmempty = false;

		return m.render();
	}
});
