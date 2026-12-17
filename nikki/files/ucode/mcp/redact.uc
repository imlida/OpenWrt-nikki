'use strict';

// Hiding credentials from the assistant.
//
// A YAML file is shown with the values of its credential fields replaced by markers such as
// "<hidden#3>", while every other byte stays as it is, so that edit_file works on the text the
// assistant saw. yq tells where the values are; the result is parsed again to prove that every
// one of them is gone, and nothing is shown otherwise.

import * as fs from 'fs';
import { shellquote } from '/etc/nikki/ucode/include.uc';
import { HIDDEN } from '/etc/nikki/ucode/mcp/schema.uc';
import { run, state_dir } from '/etc/nikki/ucode/mcp/common.uc';

// any marker of a hidden value
export const HIDDEN_PATTERN = /<hidden(#[0-9]+)?>/;

function set_of(names) {
	const set = {};
	for (let name in names) {
		set[name] = true;
	}
	return set;
}

// keys whose values are credentials wherever they appear, including everything below them
const SECRET_KEYS = set_of([
	'secret', 'authentication', 'users', 'username', 'password', 'passwd', 'passphrase', 'uuid', 'psk',
	'pre-shared-key', 'private-key', 'private-key-passphrase', 'token', 'auth', 'auth-str', 'auth_str',
	'obfs-password', 'protocol-param', 'key', 'ss-config', 'vmess-config', 'inbounduser'
]);

// keys of proxies and listeners that are known not to be credentials: every other value of
// them is hidden, so that the fields of protocols unknown to this list do not leak
const PLAIN_KEYS = set_of([
	'name', 'type', 'server', 'port', 'ports', 'listen', 'ip-version', 'udp', 'udp-over-tcp', 'udp-over-tcp-version',
	'interface-name', 'routing-mark', 'tfo', 'mptcp', 'dialer-proxy', 'cipher', 'network', 'tls', 'sni', 'servername',
	'alpn', 'skip-cert-verify', 'client-fingerprint', 'fingerprint', 'flow', 'packet-encoding', 'packet-addr', 'xudp',
	'global-padding', 'authenticated-length', 'alterid', 'plugin', 'mode', 'host', 'path', 'method', 'user-agent',
	'max-early-data', 'early-data-header-name', 'v2ray-http-upgrade', 'v2ray-http-upgrade-fast-open',
	'grpc-service-name', 'public-key', 'short-id', 'enabled', 'enable', 'protocol', 'max-connections', 'min-streams',
	'max-streams', 'padding', 'statistic', 'only-tcp', 'up', 'down', 'hop-interval', 'congestion-controller',
	'udp-relay-mode', 'reduce-rtt', 'request-timeout', 'heartbeat-interval', 'max-udp-relay-packet-size', 'fast-open',
	'disable-sni', 'max-open-streams', 'max-idle-time', 'ip', 'ipv6', 'allowed-ips', 'reserved', 'mtu', 'dns',
	'remote-dns-resolve', 'persistent-keepalive', 'workers', 'version', 'disable-mtu-discovery', 'transport',
	'multiplexing', 'idle-session-check-interval', 'idle-session-timeout', 'min-idle-session', 'rule', 'proxy',
	'target', 'stack', 'device', 'auto-route', 'auto-detect-interface', 'strict-route'
]);

// other keys that look like the name of a credential: their own value is hidden, wherever they are
const SECRET_KEY_PATTERN = /pass(word|wd|phrase)|secret|token|private|credential|psk|auth|uuid|key/;

// comments that look like credentials, e.g. a proxy that was commented out
const SECRET_COMMENT = /(password|passwd|passphrase|uuid|psk|pre-shared-key|private-key|token|secret|auth|key)["']?[ \t]*[:=]|:\/\/[^ \t\/]*@|(ss|ssr|vmess|vless|trojan|hysteria2?|hy2|tuic|snell|anytls|wireguard|socks5?):\/\//i;

// Files that may hold credentials: everything but the rule sets.
export function is_sensitive(rel) {
	return substr(rel, 0, 18) != 'run/providers/rule';
};

// words that only sound like one: "Authority" is a section of DNS answers
const PLAIN_WORDS = /authorit(y|ies|ative)/g;

function looks_secret(key) {
	return !PLAIN_KEYS[key] && match(replace(key, PLAIN_WORDS, ''), SECRET_KEY_PATTERN) != null;
}

// path: the keys and indexes leading to a value
function is_secret(path) {
	// the key of the value itself, or of the list it is in
	let nearest = null;
	for (let part in path) {
		if (type(part) == 'string') {
			nearest = lc(part);
			if (SECRET_KEYS[nearest]) {
				return true;
			}
		}
	}
	if (nearest != null && looks_secret(nearest)) {
		return true;
	}
	// below: the index after which the fields of a proxy start
	let below;
	if (path[0] == 'proxies' || path[0] == 'listeners') {
		below = 1;
	} else if (path[0] == 'proxy-providers') {
		if (path[2] == 'url' || path[2] == 'header') {
			return true;
		}
		if (path[2] != 'payload') {
			return false;
		}
		below = 3;
	} else {
		// the address of a rule set is shown, the headers sent to it are not
		return path[0] == 'rule-providers' && path[2] == 'header';
	}
	// the nearest key decides
	for (let i = length(path) - 1; i > below; i--) {
		if (type(path[i]) == 'string') {
			return !PLAIN_KEYS[lc(path[i])];
		}
	}
	return true;
}

// JSON, e.g. answers of the core API: only the keys decide here.
export function redact_json(value, hide) {
	switch (type(value)) {
	case 'array':
		return map(value, (item) => redact_json(item, hide));
	case 'object':
		const out = {};
		for (let key in value) {
			out[key] = redact_json(value[key], hide || SECRET_KEYS[lc(key)] == true || looks_secret(lc(key)));
		}
		return out;
	default:
		return (hide && value != null) ? HIDDEN : value;
	}
};

// free text, e.g. log lines

// schemes of addresses that are no credentials by themselves
const NETWORK_SCHEMES = set_of([ 'http', 'https', 'ws', 'wss', 'tcp', 'udp', 'tls', 'quic', 'h3', 'dhcp', 'system', 'rcode' ]);

const URL_PATTERN = /([A-Za-z][A-Za-z0-9+.-]*):\/\/([^\/ \t"'<>@\\]*@)?([^\/ \t"'<>?#\\]*)([\/?#][^ \t"'<>\\]*)?/g;

// The address of a subscription or a provider is a credential, and so is a share link: of the
// URLs in a text only the hosts are kept.
export function redact_text(text) {
	return replace(text, URL_PATTERN, (all, scheme, userinfo, host, rest) => {
		if (!NETWORK_SCHEMES[lc(scheme)]) {
			return `${scheme}://${HIDDEN}`;
		}
		return `${scheme}://${userinfo ? `${HIDDEN}@` : ''}${host}${length(rest) > 1 ? substr(rest, 0, 1) + HIDDEN : (rest ?? '')}`;
	});
};

// yq

// keys of a profile that cannot hold credentials but can be very long
const SCALARS = 'select(tag == "!!map") | .[] | select(key != "rules" and key != "sub-rules" and key != "proxy-groups") | .. | select(kind == "scalar" and tag != "!!null")';
const COMMENTS = '.. | select(line_comment != "") | [line, line_comment]';
const LOCATE = `(tag), (${SCALARS} | [line, column, style, (parent | style), path]), (${COMMENTS})`;
const VERIFY = `(${SCALARS} | select(tag == "!!str" and test("^<hidden#[0-9]+>$")) | [., path]), ([${SCALARS}] | length)`;

// without the preprocessing of header comments, which shifts the line numbers
function yq(expression, path) {
	const result = run(`yq -M --header-preprocess=false -o json -I 0 ${shellquote(expression)} ${shellquote(path)}`);
	if (result.code != 0) {
		return null;
	}
	const values = [];
	for (let line in split(result.output, '\n')) {
		// "[]" is what yq prints for a list expression that matched nothing
		if (line != '' && line != '[]') {
			try {
				push(values, json(line));
			} catch (e) {
				return null;
			}
		}
	}
	return values;
}

function temp_path(name) {
	return `${state_dir()}/${name}.${fs.readlink('/proc/self')}`;
}

// Run a function on a private temporary file with the given content.
export function with_temp(content, callback) {
	const path = temp_path('view');
	fs.writefile(path, content);
	let result;
	let error;
	try {
		result = callback(path);
	} catch (e) {
		error = e;
	}
	fs.unlink(path);
	if (error) {
		die(error.message);
	}
	return result;
};

// scanning: where a value that starts at offset p ends

function is_blank(c) {
	return c == 32 || c == 9 || c == 13;
}

function scan_double(raw, p) {
	const n = length(raw);
	for (let i = p + 1; i < n; i++) {
		const c = ord(raw, i);
		if (c == 92) {
			// the escaped character
			i++;
		} else if (c == 34) {
			return i + 1;
		}
	}
	return null;
}

function scan_single(raw, p) {
	const n = length(raw);
	for (let i = p + 1; i < n; i++) {
		if (ord(raw, i) == 39) {
			if (ord(raw, i + 1) != 39) {
				return i + 1;
			}
			// '' is a quote inside the value
			i++;
		}
	}
	return null;
}

function scan_plain(raw, p, line_end, flow) {
	let i = p;
	for (; i < line_end; i++) {
		const c = ord(raw, i);
		if (c == 35 && i > p && is_blank(ord(raw, i - 1))) {
			// a comment
			break;
		}
		if (flow && (c == 44 || c == 125 || c == 93)) {
			break;
		}
	}
	while (i > p && is_blank(ord(raw, i - 1))) {
		i--;
	}
	return i;
}

function indent_of(line) {
	return length(match(line, /^ */)[0]);
}

// A block scalar ("|" or ">"): the rest of the line and the following lines that are indented deeper.
function scan_block(lines, starts, l) {
	const header_indent = indent_of(lines[l]);
	let content_indent = null;
	let last = l;
	for (let i = l + 1; i < length(lines); i++) {
		if (trim(lines[i]) == '') {
			continue;
		}
		const indent = indent_of(lines[i]);
		if (content_indent == null) {
			if (indent <= header_indent) {
				break;
			}
			content_indent = indent;
		} else if (indent < content_indent) {
			break;
		}
		last = i;
	}
	return starts[last] + length(lines[last]);
}

// the byte order mark: three bytes that are not a column
const BOM = '\ufeff';

// Columns count characters, strings count bytes.
function byte_offset(line, column, skip) {
	let chars = 0;
	for (let i = skip; i < length(line); i++) {
		if ((ord(line, i) & 0xC0) != 0x80) {
			chars++;
			if (chars == column) {
				return i;
			}
		}
	}
	return null;
}

// The byte range of the value that yq reported as [ line, column, style, style of the parent, path ].
function find_value(raw, lines, starts, record) {
	const l = record[0] - 1;
	const line = lines[l];
	if (line == null) {
		return null;
	}
	const column = byte_offset(line, record[1], (l == 0 && substr(line, 0, 3) == BOM) ? 3 : 0);
	if (column == null) {
		return null;
	}
	const line_end = starts[l] + length(line);
	let p = starts[l] + column;
	// an anchor or a tag in front of the value stays
	while (p < line_end && (ord(raw, p) == 38 || ord(raw, p) == 33)) {
		while (p < line_end && !is_blank(ord(raw, p))) {
			p++;
		}
		while (p < line_end && is_blank(ord(raw, p))) {
			p++;
		}
	}
	if (p >= line_end) {
		return null;
	}
	const first = ord(raw, p);
	let style = record[2];
	if (style == 'tagged' || style == '<unknown>') {
		// a value with a tag: yq does not tell how it is written, its first character does
		style = first == 34 ? 'double' : first == 39 ? 'single' : first == 124 ? 'literal' : first == 62 ? 'folded' : '';
	}
	let end;
	switch (style) {
	case 'double':
		end = first == 34 ? scan_double(raw, p) : null;
		break;
	case 'single':
		end = first == 39 ? scan_single(raw, p) : null;
		break;
	case 'literal':
		end = first == 124 ? scan_block(lines, starts, l) : null;
		break;
	case 'folded':
		end = first == 62 ? scan_block(lines, starts, l) : null;
		break;
	case '':
		end = (first == 34 || first == 39 || first == 124 || first == 62) ? null : scan_plain(raw, p, line_end, record[3] == 'flow');
		break;
	default:
		end = null;
	}
	if (end == null || end <= p) {
		return null;
	}
	return { start: p, end: end };
}

function count_newlines(text) {
	return length(split(text, '\n')) - 1;
}

function newlines(count) {
	let text = '';
	for (let i = 0; i < count; i++) {
		text += '\n';
	}
	return text;
}

// The content with every span replaced by its text; null when the spans do not fit.
function apply_spans(raw, spans) {
	const parts = [];
	let position = 0;
	for (let span in spans) {
		if (span.start < position || span.end < span.start || span.end > length(raw)) {
			return null;
		}
		push(parts, substr(raw, position, span.start - position), span.text);
		position = span.end;
	}
	push(parts, substr(raw, position));
	return join('', parts);
}

// Hiding costs two runs of yq over the whole file, and a large file is read in several calls.
// So the spans are kept for the next call: in the state directory (in RAM, for root only),
// together with the very content they were found and proven for. They are used again only for
// exactly that content and for these rules. Small files are not worth it.
const CACHE_ENTRIES = 2;
const CACHE_MIN = 16 * 1024;
const CACHE_MAX = 2 * 1024 * 1024;

let rules = null;

// changes whenever this file is replaced, for example by an update of the package
function rules_stamp() {
	if (rules == null) {
		const stat = fs.stat('/etc/nikki/ucode/mcp/redact.uc');
		rules = stat != null ? `${stat.size}:${stat.mtime}` : false;
	}
	return rules;
}

function cache_dir() {
	const dir = `${state_dir()}/views`;
	fs.mkdir(dir, 0700);
	return dir;
}

// null for content that is not kept
function cache_path(key, raw) {
	const name = hexenc(key);
	if (length(raw) < CACHE_MIN || length(raw) > CACHE_MAX || length(name) > 200 || !rules_stamp()) {
		return null;
	}
	return `${cache_dir()}/${name}`;
}

// an entry is "<length of the header>\n<header><content>", written in one piece
function cache_load(key, raw) {
	const path = cache_path(key, raw);
	const data = path != null ? fs.readfile(path) : null;
	if (data == null) {
		return null;
	}
	const newline = index(data, '\n');
	const size = newline > 0 ? int(substr(data, 0, newline)) : 0;
	if (!(size > 0) || substr(data, newline + 1 + size) != raw) {
		return null;
	}
	let header;
	try {
		header = json(substr(data, newline + 1, size));
	} catch (e) {
		return null;
	}
	return (type(header) == 'object' && header.rules == rules_stamp() && type(header.spans) == 'array') ? header.spans : null;
}

function cache_store(key, raw, spans) {
	const path = cache_path(key, raw);
	if (path == null) {
		return;
	}
	const header = sprintf('%J', { rules: rules_stamp(), spans: spans });
	const temp = `${path}.${fs.readlink('/proc/self')}`;
	if (fs.writefile(temp, `${length(header)}\n${header}${raw}`) == null || !fs.chmod(temp, 0600) || !fs.rename(temp, path)) {
		fs.unlink(temp);
		return;
	}
	// the newest few are enough; what an interrupted call left behind goes as well
	const dir = cache_dir();
	const entries = [];
	for (let name in (fs.lsdir(dir) ?? [])) {
		const mtime = fs.stat(`${dir}/${name}`)?.mtime ?? 0;
		if (index(name, '.') >= 0) {
			if (time() - mtime > 60) {
				fs.unlink(`${dir}/${name}`);
			}
		} else if (`${dir}/${name}` != path) {
			push(entries, { path: `${dir}/${name}`, mtime: mtime });
		}
	}
	const others = sort(entries, (a, b) => b.mtime - a.mtime);
	for (let i = CACHE_ENTRIES - 1; i < length(others); i++) {
		fs.unlink(others[i].path);
	}
}

// yq gets a private copy of the content, so that it sees the very bytes that are hidden here
// even while the file is being replaced.
function hide(raw) {
	const records = with_temp(raw, (temp) => yq(LOCATE, temp));
	if (records == null || !length(records)) {
		return { error: 'it is not valid YAML' };
	}
	if (records[0] != '!!map' && records[0] != '!!null') {
		return { error: 'it is not a YAML mapping (a list of share links, for example, cannot be shown without its credentials)' };
	}
	const lines = split(raw, '\n');
	const starts = [];
	let offset = 0;
	for (let line in lines) {
		push(starts, offset);
		offset += length(line) + 1;
	}
	let spans = [];
	const expected = [];
	const covered = {};
	const comments = [];
	let scalars = 0;
	for (let i = 1; i < length(records); i++) {
		const record = records[i];
		if (type(record) != 'array') {
			return { error: 'it holds more than one YAML document' };
		}
		if (length(record) == 2) {
			push(comments, record);
			continue;
		}
		scalars++;
		if (!is_secret(record[4])) {
			continue;
		}
		const span = find_value(raw, lines, starts, record);
		if (span == null) {
			return { error: `the value in line ${record[0]} is written in a way that cannot be hidden reliably` };
		}
		span.newlines = count_newlines(substr(raw, span.start, span.end - span.start));
		for (let l = record[0] - 1; l <= record[0] - 1 + span.newlines; l++) {
			covered[l] = true;
		}
		push(spans, span);
		push(expected, record[4]);
	}
	// yq reports the values in the order of the file; anything else fails the proof below
	for (let i = 0; i < length(spans); i++) {
		spans[i].mark = `<hidden#${i + 1}>`;
		// a value of several lines keeps its lines, so that the line numbers stay
		spans[i].text = spans[i].mark + newlines(spans[i].newlines);
		expected[i] = sprintf('%J', [ spans[i].mark, expected[i] ]);
	}
	// comments on lines of their own
	for (let l = 0; l < length(lines); l++) {
		const comment = covered[l] ? null : match(lines[l], /^[ \t]*#/);
		if (comment != null && match(lines[l], SECRET_COMMENT)) {
			const start = starts[l] + length(comment[0]);
			const end = starts[l] + length(rtrim(lines[l]));
			if (end > start) {
				push(spans, { start: start, end: end, text: ` ${HIDDEN}` });
			}
		}
	}
	// comments behind a value: yq tells the line and the text
	for (let record in comments) {
		if (!match(record[1], SECRET_COMMENT)) {
			continue;
		}
		const l = record[0] - 1;
		const line = lines[l] ?? '';
		const at = rindex(line, record[1]);
		let hash = at;
		while (hash > 0 && is_blank(ord(line, hash - 1))) {
			hash--;
		}
		if (at < 0 || hash < 1 || ord(line, hash - 1) != 35) {
			return { error: `the comment in line ${record[0]} cannot be hidden reliably` };
		}
		const span = { start: starts[l] + hash, end: starts[l] + length(rtrim(line)), text: ` ${HIDDEN}` };
		// nothing to do when it is part of a hidden value of several lines
		if (!length(filter(spans, (x) => x.start <= span.start && x.end >= span.end))) {
			push(spans, span);
		}
	}
	spans = sort(spans, (a, b) => a.start - b.start);
	const text = apply_spans(raw, spans);
	if (text == null) {
		return { error: 'its hidden values overlap' };
	}
	// the proof: the same values, and only they, are markers now, and nothing else moved
	const proof = with_temp(text, (temp) => yq(VERIFY, temp));
	if (proof == null || length(proof) != length(expected) + 1 || proof[length(expected)] != scalars) {
		return { error: 'hiding its credentials did not work out' };
	}
	for (let i = 0; i < length(expected); i++) {
		if (sprintf('%J', proof[i]) != expected[i]) {
			return { error: 'hiding its credentials did not work out' };
		}
	}
	return { text: text, spans: spans };
}

// Returns { text, spans } where spans are the hidden byte ranges { start, end, mark } of the file
// in order, or { error } when the file cannot be shown without its credentials. key names the
// file when path is a copy of it that is about to replace it.
export function redact_file(path, key) {
	const raw = fs.readfile(path);
	if (raw == null) {
		return { error: 'it cannot be read' };
	}
	if (index(raw, '\0') >= 0) {
		return { error: 'it is a binary file' };
	}
	if (trim(raw) == '') {
		return { text: raw, spans: [] };
	}
	const known = cache_load(key ?? path, raw);
	const again = known != null ? apply_spans(raw, known) : null;
	if (again != null) {
		return { text: again, spans: known };
	}
	const view = hide(raw);
	if (view.error == null) {
		cache_store(key ?? path, raw, view.spans);
	}
	return view;
};

function leading_newlines(text) {
	return length(match(text, /^\n*/)[0]);
}

// Apply an edit that was written against the redacted view to the raw content: old_text may
// include markers of hidden values, and new_text may place them again.
// Returns { content, protect } or { error }; protect lists the byte ranges of content that
// have to be hidden afterwards, see still_hidden().
export function edit_hidden(view, raw, old_text, new_text) {
	const first = index(view.text, old_text);
	if (first < 0) {
		return { error: 'old_text was not found in the file; read the file again and copy the exact text, including spaces, indentation and the markers of hidden values.' };
	}
	if (index(substr(view.text, first + length(old_text)), old_text) >= 0) {
		return { error: 'old_text occurs more than once; include more surrounding lines so that it is unique.' };
	}
	const last = first + length(old_text);
	// a hidden value is longer or shorter in the raw content than its marker in the view
	let passed = 0;
	let shift = 0;
	let inner = 0;
	const inside = {};
	const before = [];
	const after = [];
	for (let span in view.spans) {
		const view_start = span.start - passed;
		const view_end = view_start + length(span.text);
		const grow = (span.end - span.start) - length(span.text);
		passed += grow;
		if (view_end <= first) {
			shift += grow;
			push(before, span);
		} else if (view_start >= last) {
			push(after, span);
		} else if (view_start >= first && view_end <= last) {
			inner += grow;
			if (span.mark != null) {
				inside[span.mark] = span;
			}
		} else {
			return { error: 'old_text must contain a hidden value completely or not at all (one that spans several lines includes the empty lines after its marker).' };
		}
	}
	const raw_start = first + shift;
	const raw_end = last + shift + inner;
	// put the hidden values back where new_text has their markers
	const parts = [];
	const protect = [];
	const used = {};
	let rest = new_text;
	let length_so_far = 0;
	for (let m = match(rest, HIDDEN_PATTERN); m != null; m = match(rest, HIDDEN_PATTERN)) {
		const at = index(rest, m[0]);
		const span = inside[m[0]];
		if (span == null) {
			return { error: `new_text contains "${m[0]}", which is not a hidden value of old_text: hidden values can only be kept where they are or moved within one edit, never written.` };
		}
		if (used[m[0]]) {
			return { error: `new_text contains "${m[0]}" more than once.` };
		}
		used[m[0]] = true;
		const value = substr(raw, span.start, span.end - span.start);
		push(parts, substr(rest, 0, at), value);
		length_so_far += at;
		push(protect, { start: raw_start + length_so_far, end: raw_start + length_so_far + length(value) });
		length_so_far += length(value);
		rest = substr(rest, at + length(m[0]));
		// The empty lines after the marker of a value of several lines stand for its further
		// lines: they go, but the line break that ends the value stays.
		if (span.newlines) {
			const here = leading_newlines(rest);
			const following = here + (here == length(rest) ? leading_newlines(substr(view.text, last)) : 0);
			rest = substr(rest, min(here, span.newlines, max(0, following - 1)));
		}
	}
	push(parts, rest);
	const replacement = join('', parts);
	// the hidden values around the edit stay hidden as well
	const moved = length(replacement) - (raw_end - raw_start);
	for (let span in before) {
		push(protect, { start: span.start, end: span.end });
	}
	for (let span in after) {
		push(protect, { start: span.start + moved, end: span.end + moved });
	}
	return {
		content: substr(raw, 0, raw_start) + replacement + substr(raw, raw_end),
		protect: sort(protect, (a, b) => a.start - b.start)
	};
};

// Whether every byte range of protect is still hidden in the view of the changed file.
export function still_hidden(view, protect) {
	let i = 0;
	for (let range in protect) {
		while (i < length(view.spans) && view.spans[i].end < range.end) {
			i++;
		}
		if (i >= length(view.spans) || view.spans[i].start > range.start) {
			return false;
		}
	}
	return true;
};
