#!/usr/bin/ucode

'use strict';

// The core downloads the geodata it lacks while it reads the profile: from GitHub only, for up to
// 90 seconds per file and straight into the final file. Where GitHub is slow or blocked, every
// start hangs and then fails, and the part of the file that arrived makes the next start hang too.
// So the service gets the geodata itself before it runs the core:
//
//   ucode -S geodata.uc <facts of the profile> <home directory of the core> <result file>
//
// reads from the facts (see FACTS_YQ in the init script) which databases the core is going to
// load, checks the files that are there, and downloads the ones that are missing or damaged, from
// the mirrors of the source first. It prints what it does, one line each, and writes "ok" to the
// result file, or "failed" and in the next line what the user can do about it.
//
// Without the result file it only reports, and changes nothing: one line for every database that
// the profile needs, with its state and the hosts it would be downloaded from.

import * as fs from 'fs';

const FACTS_PATH = ARGV[0];
const HOME_DIR = ARGV[1];
const RESULT_PATH = ARGV[2];

// where the core gets its geodata from by default
const REPOSITORY = 'MetaCubeX/meta-rules-dat';
// jsDelivr serves the same files, and is reachable where GitHub is not
const MIRRORS = [ 'fastly.jsdelivr.net', 'testingcf.jsdelivr.net', 'gcore.jsdelivr.net', 'cdn.jsdelivr.net' ];

// names: what the core takes for the database when it finds it in its home directory, in any case.
// source: the file of the repository. url: the key in geox-url.
const DATABASES = {
	mmdb: { title: 'GeoIP', names: [ 'country.mmdb', 'geoip.db', 'geoip.metadb' ], name: 'geoip.metadb', source: 'geoip.metadb', format: 'mmdb' },
	geoip: { title: 'GeoIP', names: [ 'geoip.dat' ], name: 'GeoIP.dat', source: 'geoip.dat', format: 'dat' },
	geosite: { title: 'GeoSite', names: [ 'geosite.dat' ], name: 'GeoSite.dat', source: 'geosite.dat', format: 'dat' },
	asn: { title: 'ASN', names: [ 'asn.mmdb' ], name: 'ASN.mmdb', source: 'GeoLite2-ASN.mmdb', format: 'mmdb' }
};

// A source is given up when it does not connect within CONNECT_TIMEOUT seconds, or when it is
// slower than a number of bytes per second for SPEED_TIME seconds. At first that is FAST_SPEED:
// another source is likely to do better. When none does, the sources that did send the file are
// asked once more and only have to reach SLOW_SPEED, as a slow download is better than none.
// MAX_TIME is long enough for the largest database at that speed.
const CONNECT_TIMEOUT = 8;
const SPEED_TIME = 10;
const FAST_SPEED = 102400;
const SLOW_SPEED = 16384;
const MAX_TIME = 1200;

function say(text) {
	fs.stdout.write(text + '\n');
	fs.stdout.flush();
}

function text(value) {
	return type(value) == 'string' ? value : '';
}

function strings(value) {
	return type(value) == 'array' ? filter(value, (item) => type(item) == 'string') : [];
}

function shorten(value) {
	return length(value) > 80 ? substr(value, 0, 77) + '...' : value;
}

// --- what the profile needs ---

// The rules inside the payload of a logic rule, found the way the core finds them: the brackets
// one level below the outermost ones.
function nested_rules(payload) {
	const size = length(payload);
	if (ord(payload, 0) != 40 || ord(payload, size - 1) != 41)
		return [];
	const open = [];
	let ranges = [];
	for (let i = 0; i < size; i++) {
		const char = ord(payload, i);
		if (char == 40) {
			push(open, i);
		}
		else if (char == 41) {
			if (!length(open))
				return [];
			push(ranges, [ pop(open), i ]);
		}
	}
	if (length(open))
		return [];
	ranges = sort(ranges, (a, b) => a[0] - b[0]);
	const kept = [];
	for (let range in ranges) {
		if (range[0] == 0 && range[1] == size - 1)
			continue;
		if (!length(filter(kept, (outer) => outer[0] < range[0] && outer[1] > range[1])))
			push(kept, range);
	}
	return map(kept, (range) => substr(payload, range[0] + 1, range[1] - range[0] - 1));
}

// What the core loads when it reads a rule. with_target: the rule ends with the proxy it sends
// to, as in "rules"; the rules inside a logic rule and in a rule provider do not.
function scan_rule(rule, with_target, need, depth) {
	const parts = map(split(rule, ','), (part) => trim(part, ' '));
	const kind = uc(parts[0]);
	if (length(parts) < 2)
		return;
	switch (kind) {
	case 'GEOIP':
	case 'SRC-GEOIP':
		// LAN is the one country that the core knows without a database
		if (parts[1] != '' && lc(parts[1]) != 'lan')
			need('ip', `the rule "${shorten(rule)}"`);
		break;
	case 'GEOSITE':
		if (parts[1] != '')
			need('site', `the rule "${shorten(rule)}"`);
		break;
	case 'IP-ASN':
	case 'SRC-IP-ASN':
		if (parts[1] != '')
			need('asn', `the rule "${shorten(rule)}"`);
		break;
	case 'AND':
	case 'OR':
	case 'NOT':
	case 'SUB-RULE':
		if (depth >= 16 || (kind == 'SUB-RULE' && depth > 0))
			break;
		if (with_target)
			pop(parts);
		let payload = join(',', slice(parts, 1));
		if (kind == 'SUB-RULE')
			payload = `(${payload})`;
		for (let nested in nested_rules(payload))
			scan_rule(nested, false, need, depth + 1);
		break;
	}
}

function prefixed(value, prefix) {
	return index(lc(value), prefix) == 0;
}

// Which data the core loads while it reads the profile: { ip, site, asn }, each with the reason.
function profile_needs(facts) {
	const geo = type(facts.geodata) == 'object' ? facts.geodata : {};
	const needs = {};
	const need = function (what, why) {
		if (needs[what] == null)
			needs[what] = why;
	};

	// rules, sub-rules and the rule providers that are part of the profile
	for (let rule in strings(geo.rules))
		scan_rule(rule, true, need, 0);
	for (let rule in strings(geo.payloads))
		scan_rule(rule, false, need, 0);

	// dns.fake-ip-filter is only read in fake-ip mode
	if (lc(text(facts.dns_mode)) == 'fake-ip') {
		const as_rules = lc(text(geo.fake_ip_filter_mode)) == 'rule';
		for (let entry in strings(geo.fake_ip_filter)) {
			if (as_rules)
				scan_rule(entry, true, need, 0);
			else if (prefixed(entry, 'geosite:'))
				need('site', `dns.fake-ip-filter "${shorten(entry)}"`);
		}
	}

	// dns.fallback-filter only counts with fallback servers; it filters by GeoIP unless told not to
	if (geo.fallback > 0) {
		const code = geo.fallback_geoip_code;
		if (geo.fallback_geoip !== false && lc(type(code) == 'string' ? code : 'CN') != 'lan')
			need('ip', 'dns.fallback-filter.geoip');
		if (geo.fallback_geosite > 0)
			need('site', 'dns.fallback-filter.geosite');
	}

	// dns.nameserver-policy and dns.proxy-server-nameserver-policy: "geosite:cn,private", or
	// several matchers of which one is "geosite:..."
	for (let key in strings(geo.policies)) {
		const lower = lc(key);
		let hit = index(lower, 'geosite:') == 0;
		if (!hit && index(key, ',') >= 0 && index(lower, 'rule-set:') != 0)
			hit = length(filter(split(key, ','), (part) => index(part, 'geosite:') == 0)) > 0;
		if (hit)
			need('site', `the DNS policy "${shorten(key)}"`);
	}

	// sniffer.force-domain and sniffer.skip-domain
	for (let entry in strings(geo.sniffer_domains))
		if (prefixed(entry, 'geosite:'))
			need('site', `the sniffer domain "${shorten(entry)}"`);

	// sniffer.skip-src-address and sniffer.skip-dst-address: "geoip:cn,jp"
	for (let entry in strings(geo.sniffer_addresses)) {
		if (!prefixed(entry, 'geoip:'))
			continue;
		for (let country in split(split(entry, ':')[1], ','))
			if (lc(country) != 'lan')
				need('ip', `the sniffer address "${shorten(entry)}"`);
	}

	return needs;
}

// --- the files ---

// The file the core uses for a database: the first one in its home directory with one of the
// names, or else the default name.
function locate(database) {
	for (let name in sort(fs.lsdir(HOME_DIR) ?? [])) {
		if (index(database.names, lc(name)) < 0)
			continue;
		if (fs.lstat(`${HOME_DIR}/${name}`)?.type == 'directory')
			continue;
		return `${HOME_DIR}/${name}`;
	}
	return `${HOME_DIR}/${database.name}`;
}

// The file behind the links: the geodata may be kept elsewhere, e.g. in RAM, by linking to it.
function follow(path) {
	for (let hops = 0; hops < 8; hops++) {
		if (fs.lstat(path)?.type != 'link')
			break;
		const to = fs.readlink(path);
		if (!to)
			break;
		path = substr(to, 0, 1) == '/' ? to : `${fs.dirname(path)}/${to}`;
	}
	return path;
}

// Step over one value of the MMDB data format: the offset behind it, null when the data ends before
// the value does, and -1 for a value that is not known here.
function mmdb_skip(data, offset, depth) {
	const end = length(data);
	if (offset >= end)
		return null;
	const control = ord(data, offset++);
	let kind = control >> 5;
	if (kind == 0) {
		// an extended type: its number is in the next byte
		if (offset >= end)
			return null;
		kind = ord(data, offset++) + 7;
	}
	// a pointer to a value that is stored elsewhere: one to four more bytes. It is not followed,
	// as what it leads to is no part of the end of the file.
	if (kind == 1) {
		const more = ((control >> 3) & 3) + 1;
		return (offset + more > end) ? null : offset + more;
	}
	let size = control & 0x1f;
	if (size >= 29) {
		// the size does not fit in the control byte: one to three bytes follow
		const more = size - 28;
		if (offset + more > end)
			return null;
		size = [ 29, 285, 65821 ][more - 1];
		let value = 0;
		for (let i = 0; i < more; i++)
			value = value * 256 + ord(data, offset++);
		size += value;
	}
	switch (kind) {
	case 7:
	case 11:
		// a map of "size" keys and values, an array of "size" values
		if (depth >= 8)
			return -1;
		for (let left = (kind == 7) ? size * 2 : size; left > 0; left--) {
			offset = mmdb_skip(data, offset, depth + 1);
			if (offset == null || offset < 0)
				return offset;
		}
		return offset;
	case 14:
		// a boolean is its size
		return offset;
	case 2:
	case 3:
	case 4:
	case 5:
	case 6:
	case 8:
	case 9:
	case 10:
	case 15:
		// strings, bytes and numbers: "size" bytes
		return (offset + size > end) ? null : offset + size;
	default:
		return -1;
	}
}

// An MMDB file ends with its metadata: the bytes AB CD EF and "MaxMind.com", and behind them a
// map. A download that was cut off has no metadata, or not all of it. What is not understood here
// is left to the core: a file that it can use is never taken for a damaged one.
function valid_mmdb(file, size) {
	const length_of_tail = min(size, 131072);
	if (!file.seek(size - length_of_tail, 0))
		return false;
	const tail = file.read(length_of_tail) ?? '';
	// the last marker counts, as it does for the core
	let marker = length(tail);
	while (true) {
		marker = rindex(substr(tail, 0, marker), 'MaxMind.com');
		if (marker == null || marker < 0)
			return false;
		if (marker >= 3 && ord(tail, marker - 3) == 0xab && ord(tail, marker - 2) == 0xcd && ord(tail, marker - 1) == 0xef)
			break;
	}
	return mmdb_skip(tail, marker + 11, 0) != null;
}

// GeoIP.dat and GeoSite.dat are a list of protobuf messages, each one behind the byte 0A and its
// length. Following the lengths ends exactly at the end of a complete file.
function valid_dat(file, size) {
	let position = 0;
	let entries = 0;
	while (position < size) {
		if (!file.seek(position, 0))
			return false;
		const head = file.read(8) ?? '';
		if (ord(head, 0) != 0x0a)
			return false;
		let count = 0;
		let factor = 1;
		let at = 1;
		while (true) {
			const byte = ord(head, at);
			if (byte == null || at > 5)
				return false;
			count += (byte & 0x7f) * factor;
			at++;
			if (byte < 0x80)
				break;
			factor *= 128;
		}
		position += at + count;
		entries++;
	}
	return entries > 0 && position == size;
}

function valid(path, format) {
	const size = fs.stat(path)?.size;
	if (type(size) != 'int' || size <= 0)
		return false;
	const file = fs.open(path, 'r');
	if (!file)
		return false;
	const result = (format == 'mmdb') ? valid_mmdb(file, size) : valid_dat(file, size);
	file.close();
	return result;
}

// --- the sources ---

function host_of(url) {
	return lc(match(url, /^[a-z]+:\/\/([^\/?#]*)/i)?.[1] ?? '');
}

// Where to download a database from, best first. A source that someone chose is not replaced by
// another one: only the default source and jsDelivr have mirrors that hold the very same file.
function sources(database, url) {
	const github = `https://github.com/${REPOSITORY}/releases/download/latest/`;
	if (text(url) == '')
		url = github + database.source;
	// only what the core would download as well, and nothing that curl could take for an option
	if (!match(url, /^https?:\/\/[^[:space:][:cntrl:]]+$/i))
		return [];

	// the default source, in the forms that GitHub has for it
	let found = match(url, /^https:\/\/github\.com\/MetaCubeX\/meta-rules-dat\/releases\/(download\/latest|latest\/download)\/([^\/?#]+)$/i);
	if (!found)
		found = match(url, /^https:\/\/raw\.githubusercontent\.com\/MetaCubeX\/meta-rules-dat\/(release|refs\/heads\/release)\/([^\/?#]+)$/i);
	if (found)
		return [ ...map(MIRRORS, (host) => `https://${host}/gh/${REPOSITORY}@release/${found[2]}`), url ];

	// jsDelivr: the same path on its other hosts, and GitHub for the default source
	found = match(url, /^https:\/\/([a-z0-9.-]+\.jsdelivr\.net)(\/[^?#]*)$/i);
	if (found) {
		const list = [ url ];
		for (let host in MIRRORS)
			if (host != lc(found[1]))
				push(list, `https://${host}${found[2]}`);
		const file = match(found[2], /^\/gh\/MetaCubeX\/meta-rules-dat@release\/([^\/]+)$/i);
		if (file)
			push(list, github + file[1]);
		return list;
	}

	return [ url ];
}

// the host that worked for the file before, and the ones that did not answer
let good_host = null;
const bad_hosts = {};
// set once no source was fast: the files that follow are not hurried either
let patient = false;

function ordered(urls) {
	const rank = function (url) {
		const host = host_of(url);
		return host == good_host ? 0 : (bad_hosts[host] ? 2 : 1);
	};
	const list = [];
	for (let wanted = 0; wanted <= 2; wanted++)
		for (let url in urls)
			if (rank(url) == wanted)
				push(list, url);
	return list;
}

function megabytes(size) {
	return sprintf('%.1f MB', size / 1048576.0);
}

// Get what the URL has into the file: true when that is a database. A source that is given up for
// its speed only is added to "slow".
function get(database, url, temp, errors, speed, slow) {
	const host = host_of(url);
	fs.unlink(temp);
	fs.unlink(errors);
	const code = system([
		'curl', '-s', '-S', '-f', '-g', '-L',
		'--proto', '=http,https', '--proto-redir', '=http,https',
		'--connect-timeout', `${CONNECT_TIMEOUT}`,
		'--speed-limit', `${speed}`, '--speed-time', `${SPEED_TIME}`,
		'--max-time', `${MAX_TIME}`,
		'--stderr', errors, '-o', temp, '--url', url
	]);
	if (code != 0) {
		const reason = trim(replace(split(trim(fs.readfile(errors) ?? ''), '\n')[0] ?? '', /^curl: (\([0-9]+\) )?/, ''));
		say(`${host} failed: ${reason != '' ? reason : `curl exited with ${code}`}`);
		if (code == 28 && (fs.stat(temp)?.size ?? 0) > 0)
			// it ran out of time while it sent the file
			push(slow, url);
		else if (code != 22)
			// 22: the server answered, but not with the file. It may have the next one.
			bad_hosts[host] = true;
		return false;
	}
	if (!valid(temp, database.format)) {
		say(`${host} failed: what it sent is not a ${database.title} database.`);
		return false;
	}
	return true;
}

// Download a database to the path: into a file next to it, which takes its place once it is
// complete and valid. So a download that fails leaves no damaged file, and keeps a damaged file
// from being taken for a good one.
function download(database, urls, path) {
	const name = fs.basename(path);
	const temp = `${fs.dirname(path)}/.geodata.${name}.part`;
	const errors = `${temp}.err`;
	const hurried = !patient;
	const slow = [];
	let source = null;

	for (let url in ordered(urls)) {
		say(`Download ${name} from ${host_of(url)}.`);
		if (get(database, url, temp, errors, hurried ? FAST_SPEED : SLOW_SPEED, slow)) {
			source = url;
			break;
		}
	}
	if (!source && hurried && length(slow)) {
		patient = true;
		for (let url in slow) {
			say(`No source is fast: download ${name} from ${host_of(url)} once more, however long it takes.`);
			if (get(database, url, temp, errors, SLOW_SPEED, [])) {
				source = url;
				break;
			}
		}
	}

	let done = false;
	if (source) {
		const size = fs.stat(temp)?.size ?? 0;
		fs.chmod(temp, 0o644);
		if (fs.rename(temp, path)) {
			say(`${name} is ready, ${megabytes(size)}.`);
			good_host = host_of(source);
			done = true;
		}
		else {
			say(`${name} could not be saved: ${fs.error()}.`);
		}
	}
	fs.unlink(temp);
	fs.unlink(errors);
	return done;
}

// --- main ---

// The databases that the core loads for the profile: what needs them, the file, whether it is
// "ok", "missing" or "damaged", and where it comes from.
function plan(facts) {
	const geo = type(facts.geodata) == 'object' ? facts.geodata : {};
	const urls = type(geo.url) == 'object' ? geo.url : {};
	const needs = profile_needs(facts);
	// GEOIP is looked up in GeoIP.dat with "geodata-mode: true", else in the MMDB
	const wanted = { geosite: needs.site, asn: needs.asn };
	wanted[geo.dat === true ? 'geoip' : 'mmdb'] = needs.ip;

	const list = [];
	for (let key in [ 'mmdb', 'geoip', 'geosite', 'asn' ]) {
		if (wanted[key] == null)
			continue;
		const database = DATABASES[key];
		const path = locate(database);
		push(list, {
			database: database,
			why: wanted[key],
			path: path,
			name: fs.basename(path),
			state: !fs.stat(path) ? 'missing' : (valid(path, database.format) ? 'ok' : 'damaged'),
			url: text(urls[key]),
			sources: sources(database, urls[key])
		});
	}
	return list;
}

function report(list) {
	if (!length(list))
		say('The profile needs no geodata.');
	for (let item in list) {
		const size = item.state == 'missing' ? '' : `, ${megabytes(fs.stat(item.path)?.size ?? 0)}`;
		const hosts = length(item.sources) ? join(' ', map(item.sources, host_of)) : 'nowhere, its URL is not valid';
		say(`${item.name}: ${item.state}${size}, needed by ${item.why}, from ${hosts}`);
	}
}

function fetch(list) {
	// what an interrupted download left behind
	for (let name in fs.lsdir(HOME_DIR) ?? [])
		if (index(name, '.geodata.') == 0)
			fs.unlink(`${HOME_DIR}/${name}`);

	for (let item in list) {
		if (item.state == 'ok')
			continue;
		say(`${item.name} is ${item.state}, ${item.why} needs it.`);
		if (!length(item.sources)) {
			say(`Its URL is not valid: ${shorten(item.url)}`);
		}
		else if (download(item.database, item.sources, follow(item.path))) {
			continue;
		}
		// the databases that follow would not make the profile work either
		say(`${item.name} could not be downloaded.`);
		return `failed\nCheck the network of the router, set another URL in Mixin Config > GeoX Config, or upload the file to ${item.path}.`;
	}
	return 'ok';
}

if (!FACTS_PATH || !HOME_DIR)
	die('usage: geodata.uc <facts> <home directory> [result file]');

const facts = json(fs.readfile(FACTS_PATH) ?? '');
if (type(facts) != 'object')
	die(`cannot read ${FACTS_PATH}`);

if (RESULT_PATH)
	fs.writefile(RESULT_PATH, fetch(plan(facts)));
else
	report(plan(facts));
