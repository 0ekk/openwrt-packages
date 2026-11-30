#!/usr/bin/ucode
/*
 * Telegram bot for NATMap items: list, add, change, delete, switch on/off, restart, and a message
 * when a public address changes.
 *
 * Whoever controls the bot can open ports into the LAN, so it answers only private chats of the
 * configured users, forwards only to LAN hosts, asks before every change, and writes only the plain
 * options below: never scripts, tokens or commands, which run as root.
 */
'use strict';

import * as fs from 'fs';
import * as uci from 'uci';
import * as ubus from 'ubus';
import * as uloop from 'uloop';
import * as uclient from 'uclient';

const INITD = '/etc/init.d/natmap';
const STATUS_PATH = '/var/run/natmap';
const NOTIFIED = '/var/run/natmap_bot.json';
const STAGED = '/tmp/.uci/natmap';
const CA = '/etc/ssl/certs/ca-certificates.crt';
const POLL = 50;		// seconds a getUpdates call stays open
const CONFIRM = 120;		// seconds a question can be answered
const MAX_AGE = 300;		// seconds after which a command that waited at Telegram is ignored
const MAX_TRIES = 10;
const ERRORS = [ 'no answer', 'connection failed', 'timeout', 'untrusted certificate', 'certificate for another host', 'no SSL' ];

const HELP = `NATMap items
/list - items and their public addresses
/add tcp|udp PORT IP[:PORT] [name]
/set ITEM [proto=tcp|udp] [port=PORT] [to=IP[:PORT]] [name=...]
/on ITEM, /off ITEM
/restart ITEM - get a new public port
/del ITEM

Example: /add tcp 8096 192.168.1.5:8096 Jellyfin`;

const COMMANDS = [
	{ command: 'list', description: 'Items and their public addresses' },
	{ command: 'add', description: 'tcp|udp PORT IP[:PORT] [name]' },
	{ command: 'set', description: 'ITEM [proto=] [port=] [to=] [name=]' },
	{ command: 'on', description: 'ITEM' },
	{ command: 'off', description: 'ITEM' },
	{ command: 'restart', description: 'ITEM' },
	{ command: 'del', description: 'ITEM' },
	{ command: 'help', description: 'Help' }
];

function as_list(v) {
	return type(v) == 'array' ? v : (v ? split(v, /\s+/) : []);
}

// The first n bytes, without splitting a UTF-8 character.
function cut(s, n) {
	if (length(s) <= n)
		return s;

	while (n > 0 && (ord(s, n) & 0xc0) == 0x80)
		n--;

	return substr(s, 0, n);
}

// procd sends stdout to the log as info and stderr as errors.
function note(msg) {
	print(`${msg}\n`);
	fs.stdout.flush();
}

function log(msg) {
	warn(`${msg}\n`);
}

function parse_json(s) {
	try {
		return json(s);
	}
	catch (e) {
		return null;
	}
}

const cfg = uci.cursor().get_all('natmap_bot', 'main') ?? {};
const base = `${rtrim(cfg.api_url || 'https://api.telegram.org', '/')}/bot${cfg.token}`;
const users = {};

for (let id in as_list(cfg.user))
	users[id] = true;

const bus = ubus.connect();


/* Telegram API: one connection. Calls from the queue go first, getUpdates runs when it is empty. */

let client, job, body, timer, offset, fails = 0, queue = [], handle;

function finish(status, error) {
	let call = job, res = parse_json(body), wait = 0;

	job = null;

	if (status == 200 && res?.ok) {
		fails = 0;

		try {
			call.done?.(res.result);
		}
		catch (e) {
			log(`${call.method}: ${e}`);
		}
	}
	else {
		let refused = (status == 400 || status == 403);

		if (call.method != 'getUpdates' && !refused && ++call.tries < MAX_TRIES)
			unshift(queue, call);

		if (call.method == 'getUpdates' || !refused) {
			fails++;
			wait = res?.parameters?.retry_after ?? ((status == 401 || status == 404) ? 300 : min(5 << min(fails - 1, 6), 300));
		}

		// A client that failed may be in any state: the next call gets a new one.
		client = null;
		log(`${call.method}: ${res?.description ?? error ?? `HTTP status ${status}`}${wait ? `, waiting ${wait} s` : ''}`);
	}

	// Outside the callback, so that the client can be used again or freed.
	timer.set(wait * 1000 || 1);
}

function new_client() {
	let uc = uclient.new(base, null, {
		data_read: () => {
			let chunk;

			while (length(chunk = client?.read()) > 0)
				if (length(body) < 1048576)
					body += chunk;
		},
		data_eof: () => { if (job) finish(client.status().status); },
		error: (cb, code) => { if (job) finish(0, ERRORS[code] ?? ERRORS[0]); }
	});

	if (!uc)
		return null;

	if (index(base, 'https:') == 0 && !uc.ssl_init({ ca_files: [ CA ], verify: true })) {
		log('no SSL library for uclient');
		return null;
	}

	return uc;
}

function poll() {
	return {
		method: 'getUpdates',
		params: { offset, timeout: POLL, limit: 20, allowed_updates: [ 'message', 'callback_query' ] },
		done: (updates) => {
			for (let update in updates) {
				offset = update.update_id + 1;

				try {
					handle(update);
				}
				catch (e) {
					log(`update ${update.update_id}: ${e}\n${e.stacktrace?.[0]?.context ?? ''}`);
				}
			}
		}
	};
}

function pump() {
	if (job)
		return;

	job = shift(queue) ?? poll();
	body = '';
	client ??= new_client();

	if (!client || !client.set_url(`${base}/${job.method}`))
		return finish(0, ERRORS[1]);

	client.set_timeout((POLL + 15) * 1000);

	if (!client.connect() || !client.request('POST', {
		headers: { 'Content-Type': 'application/json' },
		post_data: sprintf('%J', job.params)
	}))
		finish(0, ERRORS[1]);
}

function api(method, params, done) {
	push(queue, { method, params, done, tries: 0 });

	if (job?.method == 'getUpdates') {
		// Answering an update never gets here; this is a notification during the long poll.
		client.disconnect();
		job = null;
		timer.set(1);
	}
}

function send(chat, text, keyboard) {
	api('sendMessage', {
		chat_id: chat,
		text: cut(text, 4000),
		...(keyboard ? { reply_markup: { inline_keyboard: keyboard } } : {})
	});
}


/* Items */

function cursor() {
	let c = uci.cursor();

	c.load('natmap');

	return c;
}

function items() {
	let list = [];

	cursor().foreach('natmap', 'natmap', (s) => { push(list, s); });

	return list;
}

function find_item(sid) {
	// No "cfg......" IDs: those change when another item is deleted.
	if (!match(sid ?? '', /^[A-Za-z0-9_]{1,40}$/))
		return null;

	return filter(items(), (s) => s['.name'] == sid && !s['.anonymous'])[0];
}

// Public addresses of the running items.
function mappings() {
	let res = {}, svc = bus.call('service', 'list', { name: 'natmap' });

	for (let sid, inst in svc?.natmap?.instances ?? {})
		if (inst.running) {
			let st = parse_json(fs.readfile(`${STATUS_PATH}/${inst.pid}.json`));
			res[sid] = st ? `${st.ip}:${st.port}` : null;
		}

	return res;
}

function title(s) {
	return s.comment ? `${s.comment} (${s['.name']})` : s['.name'];
}

function rule(s) {
	let to = s.forward == '1' ? ` -> ${s.forward_target}:${s.forward_port == '0' ? '(public port)' : s.forward_port}` : '';

	return `${s.udp_mode == '1' ? 'UDP' : 'TCP'} ${s.port}${to}`;
}

function describe(s, maps) {
	let state = 'off';

	if (s.enable == '1')
		state = (s['.name'] in maps) ? (maps[s['.name']] ?? 'waiting for a public address') : 'not running';

	return `${title(s)}\n${rule(s)}\n${state}`;
}

function ip4(s) {
	let m = match(s ?? '', /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/), n = 0;

	if (!m)
		return null;

	for (let i = 1; i <= 4; i++) {
		if (match(m[i], /^0./) || int(m[i]) > 255)
			return null;

		n = n * 256 + int(m[i]);
	}

	return n;
}

function parse_port(s) {
	let n = match(s ?? '', /^[1-9][0-9]{0,4}$/) ? int(s) : 0;

	return (n >= 1 && n <= 65535) ? n : null;
}

function check_target(addr) {
	let n = ip4(addr), inside = false;

	if (n == null)
		return `"${addr}" is not an IPv4 address`;

	for (let denied in as_list(cfg.deny))
		if (ip4(denied) === n)
			return `${addr} may not be forwarded to`;

	for (let net in as_list(cfg.network ?? 'lan'))
		for (let a in bus.call(`network.interface.${net}`, 'status')?.['ipv4-address'] ?? []) {
			let own = ip4(a.address), size = 1 << (32 - a.mask), first = own - own % size;

			if (n == own)
				return `${addr} is the router itself`;

			inside ||= (n > first && n < first + size - 1);
		}

	return inside ? null : `${addr} is not a LAN address`;
}

// The other item that uses the port of these options (sid null: a new item), as an error, or null.
function check_port(sid, o) {
	for (let s in items()) {
		let range = split(s.port ?? '', '-');

		if (s['.name'] != sid && (s.udp_mode == '1') == (o.udp_mode == '1') &&
		    int(o.port) >= int(range[0]) && int(o.port) <= int(range[1] ?? range[0]))
			return `Port ${o.port} is used by ${title(s)}`;
	}

	return null;
}

// Writes the options of an item, null deletes it. Returns an error or null.
function save(sid, options) {
	// A commit would include them: leave what someone is editing in a shell to them.
	if (fs.stat(STAGED)?.size)
		return 'Nothing saved: there are uncommitted changes (uci changes natmap).';

	let c = cursor();

	if (!options)
		c.delete('natmap', sid);
	else {
		if (!c.get('natmap', sid))
			c.set('natmap', sid, 'natmap');

		for (let k, v in options)
			v == '' ? c.delete('natmap', sid, k) : c.set('natmap', sid, k, v);
	}

	return c.commit('natmap') ? null : `Saving failed: ${c.error() ?? 'unknown error'}`;
}

function apply(action, sid) {
	return system([ INITD, action, sid ], 30000);
}

function new_name() {
	let used = {}, n = 1;

	for (let s in items())
		used[s['.name']] = true;

	while (used[`item${n}`])
		n++;

	return `item${n}`;
}


/* Questions: every change waits for a tap on Confirm by the same user. */

let questions = {};

function nonce() {
	let fd = fs.open('/dev/urandom'), raw = fd.read(8);

	fd.close();

	return hexenc(raw);
}

function ask(user, text, run) {
	let id = nonce();

	for (let k, q in questions)
		if (q.expires < time())
			delete questions[k];

	questions[id] = { user, run, text, expires: time() + CONFIRM };
	send(user, `${text}\n\nConfirm within ${CONFIRM / 60} minutes.`, [ [
		{ text: 'Confirm', callback_data: `yes:${id}` },
		{ text: 'Cancel', callback_data: `no:${id}` }
	] ]);
}

function answer(user, message, id, yes) {
	let q = questions[id], text = 'This question has expired.';

	if (q && q.user == user && q.expires >= time()) {
		delete questions[id];
		text = `${q.text}\n\nCancelled.`;

		if (yes) {
			let res = q.run();

			note(`user ${user}: ${replace(q.text, /\s+/g, ' ')}: ${res}`);
			text = `${q.text}\n\n${res}`;
		}
	}

	api('editMessageText', { chat_id: user, message_id: message, text });
}

function missing(sid) {
	return `There is no item "${cut(sid ?? '', 40)}". See /list.`;
}

function ask_switch(user, sid, on) {
	let s = find_item(sid);

	if (!s)
		return send(user, missing(sid));

	ask(user, `Turn ${on ? 'on' : 'off'} ${title(s)}?`, () => {
		if (!find_item(sid))
			return missing(sid);

		let err = save(sid, { enable: on ? '1' : '0' });

		if (!err)
			apply('reload', sid);

		return err ?? (on ? 'Turned on.' : 'Turned off.');
	});
}

function ask_restart(user, sid) {
	let s = find_item(sid);

	if (!s)
		return send(user, missing(sid));

	ask(user, `Restart ${title(s)}? Its public port may change.`, () => {
		apply('restart', sid);
		return 'Restarted.';
	});
}

function ask_delete(user, sid) {
	let s = find_item(sid);

	if (!s)
		return send(user, missing(sid));

	ask(user, `Delete ${describe(s, mappings())}?`, () => {
		let err = find_item(sid) ? save(sid, null) : missing(sid);

		if (!err)
			apply('stop', sid);

		return err ?? 'Deleted.';
	});
}

function clean_name(s) {
	return cut(trim(replace(s ?? '', /[[:cntrl:]]+/g, ' ')), 64);
}

// IP[:PORT] into options; returns an error or null.
function parse_target(s, o, port) {
	let m = match(s ?? '', /^([0-9.]+)(:([0-9]+))?$/), p = m?.[3] ? parse_port(m[3]) : port;

	if (!m || !p)
		return `"${cut(s ?? '', 40)}" is not IP or IP:PORT`;

	o.forward_target = m[1];
	o.forward_port = `${p}`;

	return null;
}

function ask_add(user, args) {
	let m = match(args, /^(tcp|udp)\s+([0-9]+)\s+(\S+)(\s+(.*))?$/i), port = parse_port(m?.[2]);

	if (!m || !port)
		return send(user, 'Usage: /add tcp|udp PORT IP[:PORT] [name]');

	let o = {
		enable: '1', comment: clean_name(m[5]), family: 'ipv4', udp_mode: lc(m[1]) == 'udp' ? '1' : '0',
		port: `${port}`, forward: '1', forward_mode: 'dnat', natloopback: '1'
	};
	let err = parse_target(m[3], o, port) ?? check_target(o.forward_target) ?? check_port(null, o);

	if (err)
		return send(user, err);

	ask(user, `Add ${o.comment || 'an item'}\n${rule(o)}?`, () => {
		let sid = new_name(), err = check_port(null, o) ?? save(sid, o);

		if (err)
			return err;

		apply('reload', sid);

		if (cursor().get_first('natmap', 'global', 'enable') != '1')
			return `Added as ${sid}, but NATMap itself is disabled.`;

		return `Added as ${sid}. The public address follows.`;
	});
}

function ask_set(user, args) {
	let m = match(args, /^(\S+)\s+(.+)$/), s = find_item(m?.[1]), o = {}, err;

	if (!m)
		return send(user, 'Usage: /set ITEM [proto=tcp|udp] [port=PORT] [to=IP[:PORT]] [name=...]');

	if (!s)
		return send(user, missing(m[1]));

	// name= takes the rest of the line.
	let name = match(m[2], /(^|\s)name=(.*)$/), rest = name ? substr(m[2], 0, length(m[2]) - length(name[0])) : m[2];

	if (name)
		o.comment = clean_name(name[2]);

	for (let word in split(trim(rest), /\s+/)) {
		let kv = match(word, /^(proto|port|to)=(.+)$/);

		if (!word)
			continue;

		if (kv?.[1] == 'proto' && match(kv[2], /^(tcp|udp)$/i))
			o.udp_mode = lc(kv[2]) == 'udp' ? '1' : '0';
		else if (kv?.[1] == 'port' && parse_port(kv[2]))
			o.port = kv[2];
		else if (kv?.[1] == 'to')
			err ??= parse_target(kv[2], o, parse_port(s.forward_port) ?? parse_port(o.port ?? s.port));
		else
			err ??= `"${cut(word, 40)}" is not valid here`;
	}

	if (o.forward_target && s.forward != '1')
		err ??= `${title(s)} does not forward, change that in LuCI first`;

	// Only new values are checked: what an administrator has set elsewhere stays.
	if (o.forward_target)
		err ??= check_target(o.forward_target);

	if (o.port || o.udp_mode)
		err ??= check_port(s['.name'], { ...s, ...o });

	if (!length(o))
		err ??= 'Nothing to change.';

	if (err)
		return send(user, err);

	ask(user, `Change ${title(s)} to\n${title({ ...s, ...o })}\n${rule({ ...s, ...o })}?`, () => {
		if (!find_item(s['.name']))
			return missing(s['.name']);

		let err = ((o.port || o.udp_mode) ? check_port(s['.name'], { ...s, ...o }) : null) ?? save(s['.name'], o);

		if (!err)
			apply('reload', s['.name']);

		return err ?? 'Changed.';
	});
}

function show_list(user) {
	let maps = mappings(), all = items(), keyboard = [];

	for (let s in slice(all, 0, 50))
		if (!s['.anonymous'])
			push(keyboard, [ { text: title(s), callback_data: `item:${s['.name']}` } ]);

	send(user, length(all) ? join('\n\n', map(all, (s) => describe(s, maps))) : 'There are no items.', keyboard);
}

function show_item(user, sid) {
	let s = find_item(sid);

	if (!s)
		return send(user, missing(sid));

	send(user, describe(s, mappings()), [ [
		s.enable == '1' ? { text: 'Turn off', callback_data: `off:${sid}` } : { text: 'Turn on', callback_data: `on:${sid}` },
		{ text: 'Restart', callback_data: `restart:${sid}` },
		{ text: 'Delete', callback_data: `del:${sid}` }
	] ]);
}

function command(user, name, args) {
	switch (name) {
	case 'list': return show_list(user);
	case 'item': return show_item(user, args);
	case 'add': return ask_add(user, args);
	case 'set': return ask_set(user, args);
	case 'on': return ask_switch(user, args, true);
	case 'off': return ask_switch(user, args, false);
	case 'restart': return ask_restart(user, args);
	case 'del': return ask_delete(user, args);
	default: return send(user, HELP);
	}
}


/* Updates */

let strangers = {};

function allowed(from, chat) {
	if (chat?.type == 'private' && users[`${from?.id}`])
		return true;

	if (from?.id && !strangers[`${from.id}`] && length(strangers) < 50) {
		strangers[`${from.id}`] = true;
		log(`ignoring user ${from.id}${chat?.type == 'private' ? '' : ' in a group'}, not allowed`);
	}

	return false;
}

handle = function(update) {
	let msg = update.message, cb = update.callback_query, m;

	if (msg && allowed(msg.from, msg.chat)) {
		if (time() - msg.date > MAX_AGE)
			return send(msg.from.id, 'The router was offline, please send that again.');

		m = match(msg.text ?? '', /^\/([a-z]+)(@\S+)?(\s+(.*))?$/i);
		command(msg.from.id, lc(m?.[1] ?? ''), trim(m?.[4] ?? ''));
	}
	else if (cb && allowed(cb.from, cb.message?.chat)) {
		api('answerCallbackQuery', { callback_query_id: cb.id });
		m = match(cb.data ?? '', /^([a-z]+):([A-Za-z0-9_]+)$/);

		if (m?.[1] in [ 'yes', 'no' ])
			answer(cb.from.id, cb.message.message_id, m[2], m[1] == 'yes');
		else if (m)
			command(cb.from.id, m[1], m[2]);
	}
};

function notify() {
	let maps = mappings(), old = parse_json(fs.readfile(NOTIFIED)) ?? {}, now = {}, changed = [];

	for (let s in items()) {
		let sid = s['.name'];

		if (!(sid in maps))
			continue;

		now[sid] = maps[sid] ?? old[sid];

		if (maps[sid] && maps[sid] != old[sid])
			push(changed, describe(s, maps));
	}

	fs.writefile(NOTIFIED, sprintf('%J', now));

	if (length(changed))
		for (let user in keys(users))
			send(int(user), join('\n\n', changed));
}

uloop.init();
timer = uloop.timer(1, pump);
api('setMyCommands', { commands: COMMANDS });

if (cfg.notify != '0') {
	let settle = uloop.timer(1000, notify);

	bus.listener('natmap.update', () => { settle.set(1000); });
}

note(length(users) ? 'started' : 'started without users: message the bot, then add the user ID logged here');
uloop.run();
