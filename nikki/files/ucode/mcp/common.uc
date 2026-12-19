'use strict';

// Helpers shared by the modules of the MCP server.

import * as fs from 'fs';
import { cursor } from 'uci';
import { connect } from 'ubus';
import { shellquote, package_version, core_version as installed_core_version } from '/etc/nikki/ucode/include.uc';

export const CONFIG = 'nikki';

export const HOME_DIR = '/etc/nikki';
export const PROFILES_DIR = `${HOME_DIR}/profiles`;
export const SUBSCRIPTIONS_DIR = `${HOME_DIR}/subscriptions`;
export const MIXIN_FILE_PATH = `${HOME_DIR}/mixin.yaml`;
export const RUN_DIR = `${HOME_DIR}/run`;
export const RUN_PROFILE_PATH = `${RUN_DIR}/config.yaml`;
export const RULE_PROVIDERS_DIR = `${RUN_DIR}/providers/rule`;
export const PROXY_PROVIDERS_DIR = `${RUN_DIR}/providers/proxy`;

export const LOG_DIR = '/var/log/nikki';
export const LOG_PATHS = { app: `${LOG_DIR}/app.log`, core: `${LOG_DIR}/core.log` };

export const TEMP_DIR = '/var/run/nikki';
export const HIJACKED_FLAG_PATH = `${TEMP_DIR}/hijacked.flag`;
// what the service found out about the profile in use, see nikki.init
export const FACTS_PATH = `${TEMP_DIR}/facts.json`;

export const INIT_SCRIPT = '/etc/init.d/nikki';

// changes staged with "uci set" but not committed yet
export const STAGED_PATH = '/tmp/.uci/nikki';

// changes saved in LuCI but not applied yet, kept per login
const LUCI_STAGED_PATTERN = '/var/run/rpcd/uci-*/nikki';

// state of the MCP server: the background job, the rollback journal and temporary files; it may hold secrets
export const STATE_DIR = '/var/run/nikki-mcp';

const LOCK_PATH = '/var/lock/nikki-mcp.lock';

// the environment of background commands: nothing of the request must leak into them
export const CLEAN_ENV = 'env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin';

// time

function now_ms() {
	const t = clock(true);
	return t[0] * 1000 + int(t[1] / 1000000);
}

// Seconds since boot. Unlike the wall clock it does not jump when the time is synchronized.
export function uptime() {
	return int(split(fs.readfile('/proc/uptime') ?? '0', '.')[0]);
};

// A tool call has to answer before the web server gives up on the request (uhttpd: 60 seconds),
// so everything that waits shares one budget per call.
const CALL_BUDGET_MS = 45000;

let call_started = now_ms();

export function begin_call() {
	call_started = now_ms();
};

export function remaining_ms(reserve) {
	return max(0, CALL_BUDGET_MS - (now_ms() - call_started) - (reserve ?? 0));
};

export function format_time(epoch) {
	const t = localtime(epoch);
	return sprintf('%04d-%02d-%02d %02d:%02d:%02d', t.year, t.mon, t.mday, t.hour, t.min, t.sec);
};

// processes and locking

export function run(command) {
	const process = fs.popen(`(${command}) </dev/null 2>&1`, 'r');
	if (!process) {
		return { code: -1, output: '' };
	}
	const output = process.read('all') ?? '';
	const code = process.close();
	return { code: code, output: output };
};

export function state_dir() {
	fs.mkdir(STATE_DIR, 0700);
	fs.chmod(STATE_DIR, 0700);
	return STATE_DIR;
};

// Serialize everything that changes the configuration, the files or the state of this server.
export function locked(callback) {
	fs.mkdir('/var/lock');
	// "e": close on exec, otherwise background jobs would inherit the lock and keep it
	const lock = fs.open(LOCK_PATH, 'ae');
	if (!lock) {
		die(`Cannot open ${LOCK_PATH}: ${fs.error()}`);
	}
	const deadline = now_ms() + max(3000, remaining_ms(3000));
	while (!lock.lock('xn')) {
		if (now_ms() >= deadline) {
			lock.close();
			die('Another request is changing Nikki right now; try again in a moment.');
		}
		sleep(100);
	}
	let result;
	let error;
	try {
		result = callback();
	} catch (e) {
		error = e;
	}
	lock.lock('u');
	lock.close();
	if (error) {
		die(error.message);
	}
	return result;
};

// configuration

export function open_config() {
	const uci = cursor();
	uci.load(CONFIG);
	return uci;
};

export function sections_of(uci, section_type) {
	const result = [];
	uci.foreach(CONFIG, section_type, (section) => {
		push(result, section);
	});
	return result;
};

function count_lines(path) {
	return length(filter(split(fs.readfile(path) ?? '', '\n'), (x) => trim(x) != ''));
}

// Number of changes staged with the uci command. They are part of the configuration that is
// read here, and saving the configuration saves them as well.
export function staged_changes() {
	return count_lines(STAGED_PATH);
};

// Number of changes that wait in LuCI for "Save & Apply". Nobody else sees them until then.
export function luci_changes() {
	let count = 0;
	for (let path in fs.glob(LUCI_STAGED_PATTERN) ?? []) {
		count = max(count, count_lines(path));
	}
	return count;
};

// text and files

export function plural(count, word) {
	return `${count} ${word}${count == 1 ? '' : 's'}`;
};

export function truncate(text, limit) {
	if (length(text) <= limit) {
		return text;
	}
	return `${substr(text, 0, limit)}\n... (truncated, ${length(text) - limit} more bytes)`;
};

export function file_size(path) {
	return fs.stat(path)?.size ?? 0;
};

// Replace a file in one step, keeping its permissions. Returns false on failure.
export function replace_file(path, content, temp) {
	const mode = fs.stat(path)?.mode;
	if (temp == null) {
		temp = `${path}.mcp-tmp`;
	}
	if (fs.writefile(temp, content) == null) {
		return false;
	}
	if (mode != null) {
		fs.chmod(temp, mode);
	}
	if (!fs.rename(temp, path)) {
		fs.unlink(temp);
		return false;
	}
	return true;
};

export function read_tail(path, max_bytes) {
	const stat = fs.stat(path);
	if (!stat) {
		return null;
	}
	const file = fs.open(path, 'r');
	if (!file) {
		return null;
	}
	let skipped = false;
	if (stat.size > max_bytes) {
		file.seek(stat.size - max_bytes, 0);
		skipped = true;
	}
	let data = file.read('all') ?? '';
	file.close();
	if (skipped) {
		const newline = index(data, '\n');
		data = newline >= 0 ? substr(data, newline + 1) : data;
	}
	return data;
};

function read_range(path, offset, count) {
	const file = fs.open(path, 'r');
	if (!file) {
		return null;
	}
	file.seek(offset, 0);
	const data = count == null ? file.read('all') : file.read(count);
	file.close();
	return data ?? '';
}

// Remember the end of a log, to get the lines written afterwards with log_since().
export function log_mark(path) {
	const size = file_size(path);
	const start = max(0, size - 256);
	return { path: path, size: size, tail: size > 0 ? (read_range(path, start, size - start) ?? '') : '' };
};

export function log_since(mark, count) {
	const size = file_size(mark.path);
	let offset = 0;
	// the log may have been cleared meanwhile (log.clear_at_stop), then everything is new
	if (mark.size > 0 && size >= mark.size && read_range(mark.path, mark.size - length(mark.tail), length(mark.tail)) == mark.tail) {
		offset = mark.size;
	}
	offset = max(offset, size - 1048576);
	const lines = filter(split(read_range(mark.path, offset, null) ?? '', '\n'), (x) => x != '');
	return slice(lines, -count);
};

export function last_lines(path, count) {
	const data = read_tail(path, 1048576);
	if (data == null) {
		return [];
	}
	return slice(filter(split(data, '\n'), (x) => x != ''), -count);
};

// Write a line to the app log, in the format of the service.
export function app_log(text) {
	fs.mkdir(LOG_DIR);
	const file = fs.open(LOG_PATHS.app, 'a');
	if (file) {
		file.write(`[${format_time(time())}] [MCP] ${text}\n`);
		file.close();
	}
};

// background job: service actions and subscription downloads may outlast the request of the client

export function job_path(name) {
	return `${STATE_DIR}/${name}`;
};

// Returns the description of the unfinished job, or null.
export function running_job() {
	const pid = trim(fs.readfile(job_path('pid')) ?? '');
	if (!match(pid, /^[0-9]+$/) || fs.access(job_path('code')) || !fs.access(`/proc/${pid}`)) {
		return null;
	}
	return trim(fs.readfile(job_path('name')) ?? 'a previous action');
};

export function job_busy() {
	const busy = running_job();
	if (busy) {
		die(`"${busy}" is still running; wait a moment, then check get_status or read_log.`);
	}
};

function reset_job(description) {
	state_dir();
	for (let name in [ 'pid', 'code', 'output', 'check', 'check_output' ]) {
		fs.unlink(job_path(name));
	}
	fs.writefile(job_path('name'), description);
}

// Start a shell command in the background, detached from the request, so that it is not
// interrupted when the client gives up. Call it under the lock.
export function start_job(description, command) {
	job_busy();
	reset_job(description);
	const started = run(`( trap '' HUP; ${CLEAN_ENV} ${command}; echo $? > ${job_path('code')} ) > ${job_path('output')} 2>&1 & echo $!`);
	fs.writefile(job_path('pid'), trim(started.output));
};

// Let the current process be the job, for work that is not a single shell command.
export function claim_job(description) {
	reset_job(description);
	fs.writefile(job_path('pid'), fs.readlink('/proc/self') ?? '');
};

export function finish_job(code, output) {
	fs.writefile(job_path('output'), output ?? '');
	fs.writefile(job_path('code'), `${code}\n`);
};

// Wait for the job as long as the budget of the call allows. Returns { done, code, output }.
export function wait_job(reserve) {
	while (!fs.access(job_path('code')) && remaining_ms(reserve ?? 1500) > 0) {
		sleep(100);
	}
	const code = fs.readfile(job_path('code'));
	return {
		done: code != null,
		code: code != null ? int(trim(code)) : null,
		output: trim(fs.readfile(job_path('output')) ?? '')
	};
};

// What became of the last job, for get_status: null unless it still runs or failed a short while ago.
export function job_report() {
	const name = trim(fs.readfile(job_path('name')) ?? '');
	if (name == '') {
		return null;
	}
	if (running_job() != null) {
		return { action: name, in_progress: true };
	}
	const stat = fs.stat(job_path('code'));
	const code = stat != null ? int(trim(fs.readfile(job_path('code')) ?? '')) : null;
	if (code == 0 || (stat != null && time() - stat.mtime > 900)) {
		return null;
	}
	const report = { action: name, in_progress: false };
	if (code == null) {
		// it neither runs nor left an exit code
		if (time() - (fs.stat(job_path('name'))?.mtime ?? 0) > 900) {
			return null;
		}
		report.interrupted = true;
	} else {
		report.exit_code = code;
		report.finished = format_time(stat.mtime);
	}
	const output = trim(fs.readfile(job_path('output')) ?? '');
	if (output != '') {
		report.output = truncate(output, 2000);
	}
	if (trim(fs.readfile(job_path('check')) ?? '') == '1') {
		report.check = 'failed';
		report.check_output = truncate(trim(fs.readfile(job_path('check_output')) ?? ''), 3000);
	}
	return report;
};

// service state

export function service_state() {
	const state = { running: false, pid: null };
	const conn = connect();
	if (conn) {
		const service = conn.call('service', 'list', { name: 'nikki' });
		const instance = service?.nikki?.instances?.nikki;
		state.running = instance?.running == true;
		state.pid = instance?.pid;
		conn.disconnect();
	}
	return state;
};

// The state after a service action: procd needs a moment to notice that the core is gone or there.
export function settled_state(expected) {
	let state = service_state();
	for (let i = 0; i < 15 && state.running != expected; i++) {
		sleep(200);
		state = service_state();
	}
	return state;
};

export function package_versions() {
	const versions = {};
	for (let name in [ 'nikki', 'luci-app-nikki' ]) {
		const version = package_version(name);
		if (version != null) {
			versions[name] = version;
		}
	}
	return versions;
};

export function core_version() {
	return installed_core_version();
};

// mihomo API

export function urlencode(value) {
	const text = sprintf('%s', value);
	let out = '';
	for (let i = 0; i < length(text); i++) {
		const c = ord(text, i);
		if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95 || c == 126) {
			out += chr(c);
		} else {
			out += sprintf('%%%02X', c);
		}
	}
	return out;
};

function query_string(query) {
	const parts = [];
	for (let key in query) {
		if (query[key] != null) {
			push(parts, `${urlencode(key)}=${urlencode(type(query[key]) == 'string' ? query[key] : sprintf('%J', query[key]))}`);
		}
	}
	return join('&', parts);
}

// the API settings of the running profile, read again only when the profile was replaced
let api_cache = null;

function api_settings() {
	// the service writes them for the profile in use on every start
	let facts = null;
	try {
		facts = json(fs.readfile(FACTS_PATH));
	} catch (e) {
		facts = null;
	}
	if (type(facts) == 'object') {
		return { listen: facts.api_listen, tls: facts.api_tls_listen, secret: facts.api_secret };
	}
	// a core that an older version of the service started
	const result = run(`yq -M -o json '{"listen": .external-controller, "tls": .external-controller-tls, "secret": .secret}' ${shellquote(RUN_PROFILE_PATH)}`);
	try {
		return json(result.output);
	} catch (e) {
		die(`Cannot read the API settings from the running profile: ${trim(result.output)}`);
	}
}

function api_target() {
	const stat = fs.stat(RUN_PROFILE_PATH);
	if (stat?.type != 'file') {
		die('The core has not been started yet: there is no running profile. Start the service first.');
	}
	const facts = fs.stat(FACTS_PATH);
	const stamp = `${stat.inode}:${stat.size}:${stat.mtime}:${stat.ctime}:${facts?.inode}:${facts?.mtime}`;
	if (api_cache?.stamp == stamp) {
		return api_cache.target;
	}
	const settings = api_settings();
	const listen = settings.tls ?? settings.listen;
	if (listen == null || listen == '') {
		die('The core API is disabled: set mixin.api_listen (for example "[::]:9090") and reload the service.');
	}
	const m = match(sprintf('%s', listen), /^(.*):([0-9]+)$/);
	if (!m) {
		die(`Cannot parse the API listen address "${listen}".`);
	}
	let host = m[1];
	if (host == '' || host == '0.0.0.0' || host == '::' || host == '[::]') {
		host = '127.0.0.1';
	} else if (index(host, ':') >= 0 && substr(host, 0, 1) != '[') {
		host = `[${host}]`;
	}
	const target = {
		base: `${settings.tls != null ? 'https' : 'http'}://${host}:${m[2]}`,
		secret: settings.secret != null ? sprintf('%s', settings.secret) : ''
	};
	api_cache = { stamp: stamp, target: target };
	return target;
}

// The secret goes to curl in a file of its own: every user of the router can read the command
// line of a process. Returns the path of the file, which the caller removes.
function curl_config(secret) {
	if (match(secret, /[\r\n]/)) {
		die('The API secret of the running profile contains a line break.');
	}
	const path = `${state_dir()}/curl.${fs.readlink('/proc/self')}`;
	const header = replace(replace(`Authorization: Bearer ${secret}`, /\\/g, '\\\\'), /"/g, '\\"');
	if (fs.writefile(path, `header = "${header}"\n`) == null || !fs.chmod(path, 0600)) {
		fs.unlink(path);
		die(`Cannot pass the API secret to curl: ${fs.error()}`);
	}
	return path;
}

export function api(method, path, query, body, timeout) {
	const target = api_target();
	let url = target.base + path;
	if (query != null) {
		const qs = query_string(query);
		if (qs != '') {
			url += (index(url, '?') >= 0 ? '&' : '?') + qs;
		}
	}
	// -g: brackets and braces in the URL are not patterns
	let command = `curl -g -s -S -k --connect-timeout 5 --max-time ${timeout ?? 15} -X ${shellquote(method)}`;
	const config = target.secret != '' ? curl_config(target.secret) : null;
	if (config != null) {
		command += ` -K ${shellquote(config)}`;
	}
	if (body != null) {
		command += ` -H 'Content-Type: application/json' --data-raw ${shellquote(type(body) == 'string' ? body : sprintf('%J', body))}`;
	}
	command += ` -w '\\n%{http_code}' ${shellquote(url)}`;
	const result = run(command);
	if (config != null) {
		fs.unlink(config);
	}
	const newline = rindex(result.output, '\n');
	const status = int(substr(result.output, newline + 1));
	const text = newline >= 0 ? substr(result.output, 0, newline) : '';
	if (result.code != 0 || !status) {
		die(`Cannot reach the core API at ${target.base}: ${trim(text) || `curl exited with ${result.code}`}. Is the service running?`);
	}
	let data = null;
	if (trim(text) != '') {
		try {
			data = json(text);
		} catch (e) {
			data = trim(text);
		}
	}
	return { status: status, data: data };
};

export function api_error(result) {
	const message = type(result.data) == 'object' ? (result.data.message ?? sprintf('%J', result.data)) : result.data;
	return `HTTP ${result.status}${message ? `: ${message}` : ''}`;
};
