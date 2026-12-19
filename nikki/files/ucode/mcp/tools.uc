'use strict';

import * as fs from 'fs';
import { shellquote, get_users, get_groups, get_cgroups } from '/etc/nikki/ucode/include.uc';
import { HIDDEN, TYPES, TYPE_NAMES, SECTION_NAME_PATTERN, has_control, coerce, present, suggest, describe } from '/etc/nikki/ucode/mcp/schema.uc';
import {
	CONFIG, HOME_DIR, PROFILES_DIR, SUBSCRIPTIONS_DIR, MIXIN_FILE_PATH, RUN_PROFILE_PATH, RULE_PROVIDERS_DIR, PROXY_PROVIDERS_DIR,
	LOG_DIR, LOG_PATHS, TEMP_DIR, HIJACKED_FLAG_PATH, INIT_SCRIPT,
	run, locked, remaining_ms, format_time, open_config, sections_of, staged_changes, luci_changes, plural, truncate, read_tail,
	log_mark, log_since, last_lines, job_path, job_busy, start_job, wait_job, job_report, service_state, settled_state, package_versions, core_version,
	urlencode, api, api_error
} from '/etc/nikki/ucode/mcp/common.uc';
import {
	journal_exists, journal_armed, applied_command, journal_validate, journal_begin, journal_file, journal_selection, journal_note,
	journal_abandon, journal_arm, journal_disarm, journal_confirm, journal_status, last_rollback, journal_revert
} from '/etc/nikki/ucode/mcp/journal.uc';
import { HIDDEN_PATTERN, is_sensitive, redact_json, redact_text, with_temp, redact_file, edit_hidden, still_hidden } from '/etc/nikki/ucode/mcp/redact.uc';

const RELOAD_HINT = 'Saved. Call service_control with action "reload" to apply the changes.';

const OUTPUT_LIMIT = 60000;

// a service action is given this long before the countdown to the rollback starts
const ACTION_ALLOWANCE = 60;

// helpers

// Save the configuration. Changes staged with the uci command are saved with it, which the assistant should know.
function commit(uci, warnings) {
	const staged = staged_changes();
	if (!uci.commit(CONFIG)) {
		die(`Failed to save the configuration: ${uci.error() ?? 'unknown error'}`);
	}
	if (staged > 0) {
		push(warnings, `${plural(staged, 'change')} that had been staged with the uci command but not committed ${staged == 1 ? 'was' : 'were'} saved together with this one.`);
	}
}

// Make a change under the lock. The state before the first unconfirmed change is saved first,
// so that revert_changes or the automatic rollback can restore it.
function changing(callback) {
	return locked(() => {
		const warnings = journal_begin();
		let out;
		try {
			out = callback();
		} catch (e) {
			journal_abandon();
			die(e.message);
		}
		if (length(warnings)) {
			out.warnings = [ ...warnings, ...(out.warnings ?? []) ];
		}
		return out;
	});
}

// What the assistant has to do about the unconfirmed changes (see journal_status).
function pending_hint(pending) {
	const waiting = pending.waiting_for_reload ? ' The latest of them are saved but not applied yet: service_control(action="reload") applies them.' : '';
	if (pending.rollback_in_seconds != null) {
		return `Unconfirmed changes are rolled back automatically in ${pending.rollback_in_seconds} seconds: check that everything works, then call confirm_changes to keep them (or revert_changes to undo them now).${waiting}`;
	}
	if (pending.in_effect) {
		return `Changes made here were applied but not confirmed: call confirm_changes to keep them, or revert_changes to undo them.${waiting}`;
	}
	return 'Changes made here are saved but not applied yet: apply them with service_control(action="reload"), or undo them with revert_changes.';
}

// Added to the result of the other tools while the rollback is counting down.
export function reminder(tool_name) {
	if (index([ 'get_status', 'service_control', 'select_proxy', 'confirm_changes', 'revert_changes' ], tool_name) >= 0) {
		return null;
	}
	const pending = journal_status();
	return pending?.rollback_in_seconds != null ? pending_hint(pending) : null;
};

// Text that the service or the core wrote, e.g. log lines: a string or a list of lines.
// With secrets hidden, the URLs in it are cut down to their hosts.
function shown(ctx, text) {
	if (ctx.secrets || text == null) {
		return text;
	}
	return type(text) == 'array' ? map(text, redact_text) : redact_text(text);
}

function section_ref(section, idx) {
	return section['.anonymous'] ? `@${section['.type']}[${idx}]` : section['.name'];
}

function last_delay(proxy) {
	const history = proxy?.history ?? [];
	if (!length(history)) {
		return null;
	}
	const delay = history[length(history) - 1].delay;
	return delay > 0 ? delay : 'timeout';
}

// configuration

function resolve(uci, ref) {
	if (type(ref) != 'string' || trim(ref) == '') {
		die('section must be a non-empty string');
	}
	let name = trim(ref);
	if (substr(name, 0, 6) == 'nikki.') {
		name = substr(name, 6);
	}
	let list;
	let idx = -1;
	const m = match(name, /^@?([A-Za-z0-9_]+)\[(-?[0-9]+)\]$/);
	if (m) {
		list = sections_of(uci, m[1]);
		idx = int(m[2]);
		if (idx < 0) {
			idx += length(list);
		}
		if (idx < 0 || idx >= length(list)) {
			die(`Section "${ref}" does not exist: there ${length(list) == 1 ? 'is' : 'are'} ${plural(length(list), m[1] + ' section')}.`);
		}
	} else {
		if (!match(name, SECTION_NAME_PATTERN)) {
			die(`Invalid section reference "${ref}". Use a name such as "mixin" or a reference such as "@rule[0]".`);
		}
		const section_type = uci.get(CONFIG, name);
		if (section_type == null) {
			if (TYPES[name]?.list) {
				die(`There is no section named "${name}". Sections of type ${name} are addressed as "@${name}[index]".`);
			}
			die(`Section "${ref}" does not exist.`);
		}
		list = sections_of(uci, section_type);
		for (let i = 0; i < length(list); i++) {
			if (list[i]['.name'] == name) {
				idx = i;
			}
		}
	}
	const section = list[idx];
	return { name: section['.name'], type: section['.type'], index: idx, ref: section_ref(section, idx), values: section };
}

function render(section, ref, show_secrets) {
	const t = TYPES[section['.type']];
	const out = {};
	if (ref != null) {
		out.section = ref;
	}
	if (t) {
		for (let name in t.options) {
			const def = t.options[name];
			if (section[name] != null) {
				out[name] = (def.secret && (!show_secrets || section['.type'] == 'mcp')) ? HIDDEN : present(def, section[name]);
			}
		}
	}
	for (let name in section) {
		if (substr(name, 0, 1) != '.' && !exists(out, name)) {
			out[name] = section[name];
		}
	}
	return out;
}

function gate_enabled(uci, gate) {
	const parts = split(gate, '.');
	return uci.get(CONFIG, parts[0], parts[1]) == '1';
}

function gate_hint(gate) {
	const parts = split(gate, '.');
	return `${gate} is false, so these sections are not used yet: set it with set_options(section="${parts[0]}", options={"${parts[1]}": true}).`;
}

// Explain settings that are currently ignored, for the given section types.
function config_notes(uci, types) {
	const notes = [];
	const note = (section_type, text) => {
		if (index(types, section_type) >= 0) {
			push(notes, text);
		}
	};
	if (uci.get(CONFIG, 'config', 'enabled') != '1') {
		note('config', 'config.enabled is false: the service does nothing when started.');
	}
	if (!uci.get(CONFIG, 'config', 'profile')) {
		note('config', 'config.profile is not set: select a profile file or a subscription.');
	}
	if (uci.get(CONFIG, 'config', 'core_only') == '1') {
		for (let name in [ 'config', 'mixin', 'proxy' ]) {
			note(name, 'config.core_only is true: the mixin options and the transparent proxy are ignored.');
		}
	}
	if (uci.get(CONFIG, 'proxy', 'enabled') != '1') {
		note('proxy', 'proxy.enabled is false: the transparent proxy is off.');
	}
	for (let name in TYPE_NAMES) {
		const t = TYPES[name];
		if (t.gate && !gate_enabled(uci, t.gate)) {
			const count = length(sections_of(uci, name));
			if (count > 0) {
				note(name, `${t.gate} is false: ${plural(count, name + ' section')} ${count == 1 ? 'is' : 'are'} ignored.`);
			}
		}
	}
	for (let name in TYPES.mixin.options) {
		const def = TYPES.mixin.options[name];
		if (def.gate && uci.get(CONFIG, 'mixin', name) != null && uci.get(CONFIG, 'mixin', def.gate) != '1') {
			note('mixin', `mixin.${def.gate} is false: mixin.${name} is ignored.`);
		}
	}
	return uniq(notes);
}

function profile_problem(uci, value) {
	const parts = split(value, ':', 2);
	if (parts[0] == 'file') {
		if (index(parts[1], '/') >= 0 || !fs.access(`${PROFILES_DIR}/${parts[1]}`, 'r')) {
			const files = fs.lsdir(PROFILES_DIR) ?? [];
			return `profile file "${parts[1]}" does not exist in ${PROFILES_DIR} (available: ${length(files) ? join(', ', files) : 'none'})`;
		}
	} else if (uci.get(CONFIG, parts[1]) != 'subscription') {
		const names = map(sections_of(uci, 'subscription'), (x) => x['.name']);
		return `subscription "${parts[1]}" does not exist (available: ${length(names) ? join(', ', names) : 'none'})`;
	}
	return null;
}

// Validate options for a section, collecting errors. Returns the UCI values to write (null = unset).
function validate_options(uci, section_type, section_name, current, options, errors, warnings) {
	const t = TYPES[section_type];
	const changes = {};
	if (type(options) != 'object') {
		push(errors, 'options must be an object of option names and values');
		return changes;
	}
	for (let name in options) {
		const def = t.options[name];
		if (def == null) {
			const candidates = suggest(name, keys(t.options));
			push(errors, `${name}: unknown option of ${section_type}${length(candidates) ? ` (did you mean ${join(' or ', candidates)}?)` : ''}`);
			continue;
		}
		if (def.readonly) {
			push(errors, `${name}: read-only`);
			continue;
		}
		const result = coerce(def, options[name]);
		if (result.error) {
			push(errors, `${name}: ${result.error}`);
			continue;
		}
		changes[name] = result.value;
	}
	// check the resulting section
	const merged = {};
	for (let name in t.options) {
		merged[name] = exists(changes, name) ? changes[name] : current[name];
	}
	for (let name in t.options) {
		const def = t.options[name];
		const value = merged[name];
		if (def.required && value == null) {
			push(errors, `${name}: required`);
		}
		if (!exists(changes, name) || value == null) {
			continue;
		}
		if (def.unique) {
			for (let other in sections_of(uci, section_type)) {
				if (other['.name'] != section_name && other[name] == value) {
					push(errors, `${name}: another ${section_type} section already uses "${value}"`);
				}
			}
		}
		if (def.format == 'profile') {
			const problem = profile_problem(uci, value);
			if (problem) {
				push(errors, `${name}: ${problem}`);
			}
		}
		if (def.format == 'subscription' && uci.get(CONFIG, value) != 'subscription') {
			push(errors, `${name}: subscription "${value}" does not exist`);
		}
		if (def.format == 'rule_provider_file' && !fs.access(value, 'r')) {
			push(warnings, `${name}: ${value} does not exist yet; create it with write_file.`);
		}
		if (def.gate && merged[def.gate] != '1') {
			push(warnings, `${name} is only used when ${def.gate} is true.`);
		}
		if (section_type == 'router_access_control' && index([ 'user', 'group', 'cgroup' ], name) >= 0) {
			const known = name == 'user' ? get_users() : (name == 'group' ? get_groups() : get_cgroups());
			const unknown = filter(value, (x) => index(known, x) < 0);
			if (length(unknown)) {
				push(warnings, `${name}: ${join(', ', unknown)} not found on this system, so ignored.`);
			}
		}
	}
	if (t.check) {
		const problem = t.check(merged);
		if (problem) {
			push(errors, problem);
		}
	}
	return changes;
}

function apply_changes(uci, section_name, changes) {
	for (let name in changes) {
		if (changes[name] == null) {
			uci.delete(CONFIG, section_name, name);
		} else {
			uci.set(CONFIG, section_name, name, changes[name]);
		}
	}
}

// Move a section among the sections of its type. Returns the new position.
function move_within_type(uci, section_name, section_type, position) {
	const list = sections_of(uci, section_type);
	const count = length(list);
	let current = -1;
	for (let i = 0; i < count; i++) {
		if (list[i]['.name'] == section_name) {
			current = i;
		}
	}
	let target = position < 0 ? count + position : position;
	target = max(0, min(target, count - 1));
	if (target == current) {
		return target;
	}
	const me = list[current];
	const others = filter(list, (x) => x['.name'] != section_name);
	let absolute;
	if (target < length(others)) {
		const other = others[target];
		absolute = other['.index'] - (me['.index'] < other['.index'] ? 1 : 0);
	} else {
		const other = others[length(others) - 1];
		absolute = other['.index'] - (me['.index'] < other['.index'] ? 1 : 0) + 1;
	}
	uci.reorder(CONFIG, section_name, absolute);
	return target;
}

function editable_type(section_type, action) {
	const t = TYPES[section_type];
	if (t == null) {
		die(`Sections of type "${section_type}" are not managed by this server.`);
	}
	if (t.readonly) {
		die(`The ${section_type} section can only be changed in LuCI or with the uci command.`);
	}
	if (action != 'set' && !t.list) {
		const verbs = { add: 'added', delete: 'deleted', move: 'moved' };
		die(`"${section_type}" is a single section that cannot be ${verbs[action]}; use set_options to change it.`);
	}
	if ((action == 'add' || action == 'delete') && t.addable === false) {
		die(`${section_type} sections are fixed: they cannot be added or deleted, only changed with set_options.`);
	}
	return t;
}

function with_errors(errors) {
	if (length(errors)) {
		die(`Invalid options, nothing was changed:\n- ${join('\n- ', errors)}`);
	}
}

// files

const FILE_DIRS = [
	{ prefix: 'profiles/', dir: PROFILES_DIR, yaml: 'map', writable: /\.(yaml|yml)$/, deletable: true },
	{ prefix: 'subscriptions/', dir: SUBSCRIPTIONS_DIR, yaml: 'map', writable: /\.yaml$/, deletable: false },
	{ prefix: 'run/providers/rule/', dir: RULE_PROVIDERS_DIR, yaml: 'any', writable: /./, deletable: true },
	{ prefix: 'run/providers/proxy/', dir: PROXY_PROVIDERS_DIR, yaml: 'any', writable: /./, deletable: true }
];

const SINGLE_FILES = {
	'mixin.yaml': { path: MIXIN_FILE_PATH, yaml: 'optional_map' },
	'run/config.yaml': { path: RUN_PROFILE_PATH, yaml: 'map', generated: true }
};

const PATH_HELP = 'Valid paths: profiles/<name>.yaml, subscriptions/<name>.yaml, mixin.yaml, run/config.yaml (read only), run/providers/rule/<name>, run/providers/proxy/<name>.';

function resolve_path(path, mode) {
	if (type(path) != 'string') {
		die('path must be a string');
	}
	let rel = trim(path);
	if (substr(rel, 0, length(HOME_DIR) + 1) == `${HOME_DIR}/`) {
		rel = substr(rel, length(HOME_DIR) + 1);
	}
	if (SINGLE_FILES[rel]) {
		const file = SINGLE_FILES[rel];
		if (file.generated && mode != 'read') {
			die(`${rel} is generated from the selected profile and the mixin options on every start or reload; change those instead.`);
		}
		if (mode == 'delete') {
			die(`${rel} cannot be deleted.`);
		}
		return { rel: rel, path: file.path, yaml: file.yaml };
	}
	for (let d in FILE_DIRS) {
		if (substr(rel, 0, length(d.prefix)) != d.prefix) {
			continue;
		}
		const name = substr(rel, length(d.prefix));
		if (name == '' || index(name, '/') >= 0 || substr(name, 0, 1) == '.' || length(name) > 255 || has_control(name)) {
			die(`Invalid file name "${name}".`);
		}
		if (mode == 'write' && !match(name, d.writable)) {
			die(`Files in ${d.prefix} must be named *.yaml${d.prefix == 'profiles/' ? ' or *.yml' : ''}.`);
		}
		if (mode == 'write' && match(name, /\.mrs$/)) {
			die('Binary mrs files cannot be written; use a yaml or text rule set, or an http rule provider.');
		}
		if (mode == 'delete' && !d.deletable) {
			die(`Files in ${d.prefix} cannot be deleted; delete the subscription instead.`);
		}
		let yaml = d.yaml;
		if (yaml == 'any' && !match(name, /\.(yaml|yml)$/)) {
			yaml = null;
		}
		return { rel: rel, path: `${d.dir}/${name}`, dir: d.dir, name: name, yaml: yaml };
	}
	die(`Unsupported path "${path}". ${PATH_HELP}`);
}

// returns an error message or null
function check_yaml(path, kind) {
	const result = run(`yq -M 'tag' ${shellquote(path)}`);
	if (result.code != 0) {
		return trim(result.output);
	}
	const tag = trim(split(result.output, '\n')[0] ?? '');
	if (kind == 'map' && tag != '!!map') {
		return 'the top level must be a mapping of profile keys';
	}
	if (kind == 'optional_map' && tag != '!!map' && tag != '!!null' && tag != '') {
		return 'the top level must be a mapping of profile keys (or only comments)';
	}
	return null;
}

// A subscription file must belong to an existing subscription.
function check_subscription_file(file) {
	if (file.dir != SUBSCRIPTIONS_DIR) {
		return;
	}
	const name = replace(file.name, /\.yaml$/, '');
	const uci = open_config();
	if (!match(name, SECTION_NAME_PATTERN) || uci.get(CONFIG, name) != 'subscription') {
		die(`There is no subscription named "${name}"; add it with add_section first, or write a profile to profiles/ instead.`);
	}
}

// Write a file: the new content replaces the old one only after it passed the checks.
// check, if given, gets the path of the new content and returns an error message or null.
function save_file(file, content, check) {
	if (match(content, HIDDEN_PATTERN)) {
		die(`The content contains a marker of a hidden value ("${match(content, HIDDEN_PATTERN)[0]}"), which would be written literally. Hidden values cannot be written: use edit_file to change the parts around them.`);
	}
	if (file.dir) {
		fs.mkdir(file.dir);
	}
	const temp = `${file.path}.mcp-tmp`;
	if (fs.writefile(temp, content) == null) {
		die(`Failed to write ${file.rel}: ${fs.error()}`);
	}
	let problem = file.yaml ? check_yaml(temp, file.yaml) : null;
	if (problem) {
		problem = `Invalid YAML, ${file.rel} was not changed: ${problem}`;
	} else if (check) {
		problem = check(temp);
	}
	if (problem) {
		fs.unlink(temp);
		die(problem);
	}
	// the state before the change, for the rollback
	journal_file(file.rel, file.path);
	const mode = fs.stat(file.path)?.mode;
	if (mode != null) {
		fs.chmod(temp, mode);
	}
	if (!fs.rename(temp, file.path)) {
		fs.unlink(temp);
		die(`Failed to write ${file.rel}: ${fs.error()}`);
	}
}

// With secrets hidden, the files that may hold credentials are shown without them.
function hides_secrets(ctx, file) {
	return !ctx.secrets && is_sensitive(file.rel);
}

const ALLOW_SECRETS_HINT = 'the user can allow reading secrets in LuCI: Services > Nikki > App Config > MCP Config';

// The content of a file as the assistant may see it: { text, spans } (see redact_file).
function visible_content(file) {
	const view = redact_file(file.path);
	if (view.error) {
		die(`${file.rel} cannot be shown with its credentials hidden: ${view.error}. If you need its content, ${ALLOW_SECRETS_HINT}.`);
	}
	return view;
}

function file_notes(uci, file) {
	const notes = [];
	if (substr(file.rel, 0, 14) == 'subscriptions/') {
		push(notes, `Updating the subscription replaces this file, and so does every start while its prefer option is "remote".`);
	} else if (file.rel == 'mixin.yaml' && uci.get(CONFIG, 'mixin', 'mixin_file_content') != '1') {
		push(notes, 'mixin.mixin_file_content is false, so mixin.yaml is not used yet.');
	} else if (substr(file.rel, 0, 9) == 'profiles/' && uci.get(CONFIG, 'config', 'profile') != `file:${file.name}`) {
		push(notes, `To use this profile, set config.profile to "file:${file.name}".`);
	}
	return notes;
}

// tools

function tool_get_status(args, ctx) {
	const uci = open_config();
	const state = service_state();
	const versions = package_versions();
	const get = (section, option) => uci.get(CONFIG, section, option);
	const proxy = {};
	for (let name in [ 'enabled', 'tcp_mode', 'udp_mode', 'ipv4_proxy', 'ipv6_proxy', 'ipv4_dns_hijack', 'ipv6_dns_hijack', 'router_proxy', 'lan_proxy' ]) {
		proxy[name] = present(TYPES.proxy.options[name], get('proxy', name));
	}
	const profile = get('config', 'profile');
	let profile_status = { selected: profile };
	if (profile) {
		const problem = profile_problem(uci, profile);
		profile_status.exists = problem == null;
		if (problem) {
			profile_status.problem = problem;
		}
	}
	const subscriptions = [];
	for (let s in sections_of(uci, 'subscription')) {
		push(subscriptions, {
			name: s['.name'],
			last_update: s.update,
			last_update_succeeded: present(TYPES.subscription.options.success, s.success),
			used: s.used,
			total: s.total,
			available: s.available ?? s.avaliable,
			expire: s.expire
		});
	}
	const core_api = { reachable: false };
	if (state.running) {
		try {
			const version = api('GET', '/version', null, null, 5);
			const configs = api('GET', '/configs', null, null, 5);
			core_api.reachable = version.status == 200;
			core_api.version = version.data?.version;
			core_api.mode = configs.data?.mode;
			core_api.log_level = (configs.data ?? {})['log-level'];
		} catch (e) {
			core_api.error = e.message;
		}
	}
	const hints = [];
	if (get('config', 'enabled') != '1') {
		push(hints, 'config.enabled is false: set it to true with set_options and start the service.');
	} else if (!state.running) {
		push(hints, 'The service is enabled but the core is not running: check recent_app_log and read_log(log="core").');
	}
	if (!profile) {
		push(hints, 'No profile is selected: add a subscription or a profile file and set config.profile.');
	}
	const staged = staged_changes();
	if (staged > 0) {
		push(hints, `${plural(staged, 'change')} to Nikki ${staged == 1 ? 'was' : 'were'} staged with the uci command but not committed. get_config shows them already, and the next change made here saves them for good.`);
	}
	const waiting = luci_changes();
	if (waiting > 0) {
		push(hints, `${plural(waiting, 'change')} to Nikki ${waiting == 1 ? 'waits' : 'wait'} in LuCI for "Save & Apply". They are not in effect and get_config does not show them; they are written over the configuration when the user applies them.`);
	}
	const pending = journal_status();
	if (pending != null) {
		push(hints, pending_hint(pending));
	}
	const rollback = last_rollback();
	const out = {
		service: {
			enabled: get('config', 'enabled') == '1',
			running: state.running,
			pid: state.pid,
			transparent_proxy_applied: fs.access(HIJACKED_FLAG_PATH) == true
		},
		versions: {
			nikki: versions['nikki'],
			luci_app_nikki: versions['luci-app-nikki'],
			core: core_version()
		},
		profile: profile_status,
		core_only: get('config', 'core_only') == '1',
		mixin: { mode: get('mixin', 'mode'), dns_mode: get('mixin', 'dns_mode'), log_level: get('mixin', 'log_level') },
		proxy: proxy,
		core_api: core_api,
		subscriptions: subscriptions
	};
	if (pending != null) {
		out.unconfirmed_changes = pending;
	}
	if (rollback != null) {
		out.last_rollback = rollback;
	}
	const action = job_report();
	if (action != null) {
		for (let name in [ 'output', 'check_output' ]) {
			if (action[name] != null) {
				action[name] = shown(ctx, action[name]);
			}
		}
		out.last_action = action;
		if (action.check == 'failed') {
			push(hints, `"${action.action}" was not carried out: the profile generated from the configuration failed the check, see last_action.`);
		}
	}
	out.recent_app_log = shown(ctx, last_lines(LOG_PATHS.app, 15));
	out.hints = hints;
	return out;
}

function tool_get_config(args, ctx) {
	const uci = open_config();
	const show_secrets = args.show_secrets == true;
	if (show_secrets && !ctx.secrets) {
		die(`Reading secrets is turned off, so they stay "${HIDDEN}"; you can still replace them with set_options. If you need their values, ${ALLOW_SECRETS_HINT}.`);
	}
	const grouped = {};
	const order = [ ...TYPE_NAMES ];
	for (let s in sections_of(uci, null)) {
		const section_type = s['.type'];
		if (grouped[section_type] == null) {
			grouped[section_type] = [];
			if (TYPES[section_type] == null && section_type != 'status' && section_type != 'editor') {
				push(order, section_type);
			}
		}
		push(grouped[section_type], s);
	}
	const out = {};
	for (let name in order) {
		if (args.types != null && index(args.types, name) < 0) {
			continue;
		}
		const t = TYPES[name];
		const list = grouped[name] ?? [];
		if (t?.named) {
			const named = filter(list, (x) => x['.name'] == t.named);
			out[name] = length(named) ? render(named[0], null, show_secrets) : null;
		} else {
			const items = [];
			for (let i = 0; i < length(list); i++) {
				push(items, render(list[i], section_ref(list[i], i), show_secrets));
			}
			out[name] = items;
		}
	}
	const notes = config_notes(uci, args.types ?? order);
	if (length(notes)) {
		out.notes = notes;
	}
	return out;
}

function tool_describe_config(args, ctx) {
	const intro = [
		'# Nikki configuration (/etc/config/nikki)',
		'',
		'Values are JSON: true/false for bool, integers, strings, arrays of strings for list options; null unsets an option.',
		'Changes take effect after service_control(action="reload").',
		''
	];
	return join('\n', intro) + '\n' + describe(args.types ?? TYPE_NAMES);
}

function tool_set_options(args, ctx) {
	return changing(() => {
		const uci = open_config();
		const section = resolve(uci, args.section);
		editable_type(section.type, 'set');
		const errors = [];
		const warnings = [];
		const changes = validate_options(uci, section.type, section.name, section.values, args.options, errors, warnings);
		with_errors(errors);
		if (!length(keys(changes))) {
			die('options is empty: nothing to change.');
		}
		apply_changes(uci, section.name, changes);
		commit(uci, warnings);
		journal_note(`set_options ${section.ref}: ${join(', ', keys(changes))}`);
		const fresh = resolve(open_config(), section.ref);
		const out = { section: render(fresh.values, fresh.ref, false) };
		const t = TYPES[section.type];
		if (t.gate && !gate_enabled(uci, t.gate)) {
			push(warnings, gate_hint(t.gate));
		}
		if (length(warnings)) {
			out.warnings = warnings;
		}
		out.next = RELOAD_HINT;
		return out;
	});
}

function tool_add_section(args, ctx) {
	const t = editable_type(args.type, 'add');
	return changing(() => {
		const uci = open_config();
		let name = null;
		if (t.named_items) {
			name = args.name;
			if (name == null || !match(name, SECTION_NAME_PATTERN) || length(name) > 64) {
				die(`A ${args.type} needs a name of letters, digits and "_" (for example "${args.type == 'subscription' ? 'my_sub' : 'item1'}").`);
			}
			if (uci.get(CONFIG, name) != null) {
				die(`A section named "${name}" already exists.`);
			}
		} else if (args.name != null) {
			die(`name is only used for ${join(', ', filter(TYPE_NAMES, (x) => TYPES[x].named_items))}; ${args.type} sections are anonymous.`);
		}
		const given = type(args.options) == 'object' ? args.options : {};
		const options = {};
		for (let option in t.options) {
			const def = t.options[option];
			if (def.default != null) {
				options[option] = def.default;
			}
		}
		for (let option in given) {
			options[option] = given[option];
		}
		// drop defaults of options that do not apply, e.g. url of a file rule provider
		for (let option in t.options) {
			const def = t.options[option];
			if (def.depends != null && !exists(given, option)) {
				for (let other in def.depends) {
					if (options[other] != def.depends[other]) {
						delete options[option];
					}
				}
			}
		}
		const errors = [];
		const warnings = [];
		if (type(args.options) != 'object') {
			push(errors, 'options must be an object of option names and values');
		}
		const changes = validate_options(uci, args.type, name, {}, options, errors, warnings);
		with_errors(errors);
		if (name) {
			uci.set(CONFIG, name, args.type);
		} else {
			name = uci.add(CONFIG, args.type);
			if (name == null) {
				die(`Failed to add the section: ${uci.error() ?? 'unknown error'}`);
			}
		}
		apply_changes(uci, name, changes);
		let position = length(sections_of(uci, args.type)) - 1;
		if (args.index != null) {
			position = move_within_type(uci, name, args.type, args.index);
		}
		commit(uci, warnings);
		const fresh = open_config();
		const list = sections_of(fresh, args.type);
		const added = list[position];
		journal_note(`add_section ${section_ref(added, position)}`);
		if (t.gate && !gate_enabled(fresh, t.gate)) {
			push(warnings, gate_hint(t.gate));
		}
		const out = {
			added: render(added, section_ref(added, position), false),
			total: length(list)
		};
		if (args.index != null && position < length(list) - 1) {
			push(warnings, `Sections after ${section_ref(added, position)} moved down by one index.`);
		}
		if (length(warnings)) {
			out.warnings = warnings;
		}
		out.next = args.type == 'subscription'
			? `Saved. Download it with update_subscription(name="${name}"), select it with set_options(section="config", options={"profile": "subscription:${name}"}), then reload.`
			: RELOAD_HINT;
		return out;
	});
}

function tool_delete_sections(args, ctx) {
	if (type(args.sections) != 'array' || length(args.sections) == 0) {
		die('sections must be a non-empty array of section references');
	}
	return changing(() => {
		const uci = open_config();
		const errors = [];
		const targets = [];
		for (let ref in args.sections) {
			try {
				const section = resolve(uci, ref);
				editable_type(section.type, 'delete');
				if (length(filter(targets, (x) => x.name == section.name)) == 0) {
					push(targets, section);
				}
			} catch (e) {
				push(errors, e.message);
			}
		}
		if (length(errors)) {
			die(`Nothing was deleted:\n- ${join('\n- ', errors)}`);
		}
		const warnings = [];
		const cascaded = [];
		const profile = uci.get(CONFIG, 'config', 'profile');
		for (let target in [ ...targets ]) {
			if (target.type != 'subscription') {
				continue;
			}
			if (profile == `subscription:${target.name}`) {
				push(warnings, `config.profile still selects the deleted subscription "${target.name}": select another profile before reloading.`);
			}
			const headers = sections_of(uci, 'subscription_header');
			for (let i = 0; i < length(headers); i++) {
				if (headers[i].subscription == target.name && length(filter(targets, (x) => x.name == headers[i]['.name'])) == 0) {
					push(targets, { name: headers[i]['.name'], type: 'subscription_header', ref: section_ref(headers[i], i), values: headers[i] });
					push(cascaded, section_ref(headers[i], i));
				}
			}
		}
		for (let target in targets) {
			uci.delete(CONFIG, target.name);
		}
		commit(uci, warnings);
		journal_note(`delete_sections ${join(', ', map(targets, (x) => x.ref))}`);
		const fresh = open_config();
		const remaining = {};
		for (let target in targets) {
			remaining[target.type] = length(sections_of(fresh, target.type));
		}
		// what was deleted, so that a mistake can be seen and repaired
		const content = (list) => map(list, (x) => render(x.values, x.ref, false));
		const out = {
			deleted: content(filter(targets, (x) => index(cascaded, x.ref) < 0))
		};
		if (length(cascaded)) {
			out.deleted_headers = content(filter(targets, (x) => index(cascaded, x.ref) >= 0));
		}
		out.remaining = remaining;
		if (length(filter(targets, (x) => !TYPES[x.type].named_items))) {
			push(warnings, 'Indexes of the remaining sections of these types may have changed: call get_config before using "@type[index]" references again.');
		}
		if (length(warnings)) {
			out.warnings = warnings;
		}
		out.next = RELOAD_HINT;
		return out;
	});
}

function tool_move_section(args, ctx) {
	return changing(() => {
		const uci = open_config();
		const section = resolve(uci, args.section);
		editable_type(section.type, 'move');
		const position = move_within_type(uci, section.name, section.type, args.index);
		const warnings = [];
		commit(uci, warnings);
		const list = sections_of(open_config(), section.type);
		const order = [];
		for (let i = 0; i < length(list); i++) {
			push(order, render(list[i], section_ref(list[i], i), false));
		}
		const out = {
			moved: `${section.ref} -> ${section_ref(list[position], position)}`,
			order: order
		};
		journal_note(`move_section ${out.moved}`);
		if (length(warnings)) {
			out.warnings = warnings;
		}
		out.next = RELOAD_HINT;
		return out;
	});
}

const CHECK_RESULTS = { '0': 'passed', '1': 'failed', '2': 'skipped' };

// whether the init script can check the profile without touching the running service
function check_supported() {
	return index(fs.readfile(INIT_SCRIPT) ?? '', 'check_profile') >= 0;
}

function check_output(ctx) {
	return shown(ctx, truncate(trim(fs.readfile(job_path('check_output')) ?? ''), 4000));
}

function tool_check_profile(ctx) {
	if (!check_supported()) {
		die('The installed service cannot check a profile without starting it.');
	}
	locked(() => start_job('profile check', `${INIT_SCRIPT} check_profile`));
	const job = wait_job();
	const out = { action: 'check', finished: job.done };
	if (job.done) {
		out.check = CHECK_RESULTS[`${job.code}`] ?? 'failed';
	}
	if (job.output != '') {
		out.output = shown(ctx, truncate(job.output, 4000));
	}
	if (!job.done) {
		out.hint = 'The check is still running; call it again in a moment.';
	} else if (out.check == 'failed') {
		out.hint = 'The profile generated from the configuration is not valid; output shows why. Nothing was applied, the service is untouched.';
	} else if (out.check == 'skipped') {
		out.hint = 'The profile cannot be checked before the subscription was downloaded: call update_subscription first.';
	}
	return out;
}

function tool_service_control(args, ctx) {
	const action = args.action;
	const mark = log_mark(LOG_PATHS.app);
	if (action == 'check') {
		return tool_check_profile(ctx);
	}
	let warnings = [];
	let checking = false;
	let created = false;
	let armed_before = false;
	locked(() => {
		job_busy();
		const uci = open_config();
		const enabled = uci.get(CONFIG, 'config', 'enabled') == '1';
		const running = service_state().running;
		// starting and stopping the service are changes to confirm, like those of the configuration
		const transition = action == 'stop' ? running : (enabled && !running);
		warnings = journal_validate();
		created = transition && !journal_exists();
		if (created) {
			journal_begin();
		}
		checking = action != 'stop' && enabled && args.skip_check != true && check_supported();
		armed_before = journal_armed();
		// the countdown starts before the action, which may cut off this very request
		journal_arm(ACTION_ALLOWANCE);
		const act = `${applied_command()}; exec ${INIT_SCRIPT} ${action}`;
		start_job(`service ${action}`, 'sh -c ' + shellquote(checking
			? `${INIT_SCRIPT} check_profile > ${job_path('check_output')} 2>&1; c=$?; echo $c > ${job_path('check')}; [ $c = 1 ] && exit 1; ${act}`
			: act));
	});
	const job = wait_job();
	const check = checking ? CHECK_RESULTS[trim(fs.readfile(job_path('check')) ?? '')] : null;
	if (check == 'failed') {
		// nothing was applied, so there is nothing more to confirm than before
		locked(() => {
			if (created) {
				journal_abandon(true);
			} else if (armed_before) {
				journal_arm();
			} else {
				journal_disarm();
			}
		});
		die(`The configuration was NOT applied: the profile generated from it failed the check, so the service was left as it was.\n\n${check_output(ctx)}\n\nFix the cause and try again, or undo your changes with revert_changes. Pass skip_check=true to apply without this check.`);
	}
	let seconds = null;
	locked(() => {
		if (journal_exists()) {
			journal_note(`service_control ${action}`, action == 'stop' ? 'live' : 'loaded');
			seconds = journal_arm();
		}
	});
	const state = (job.done && action == 'stop') ? settled_state(false) : service_state();
	const uci = open_config();
	const out = { action: action };
	if (check != null) {
		out.check = check;
	}
	out.finished = job.done;
	out.running = state.running;
	out.enabled = uci.get(CONFIG, 'config', 'enabled') == '1';
	if (job.done && job.code != 0) {
		out.exit_code = job.code;
	}
	if (job.output != '') {
		out.output = shown(ctx, truncate(job.output, 4000));
	}
	out.app_log = shown(ctx, log_since(mark, 50));
	if (check == 'skipped') {
		push(warnings, 'The profile could not be checked before applying, because the subscription had not been downloaded yet.');
	}
	if (length(warnings)) {
		out.warnings = warnings;
	}
	if (!job.done) {
		out.hint = 'The action is still running; check get_status and read_log in a moment.';
	} else if (action != 'stop' && !state.running) {
		out.hint = out.enabled
			? 'The core is not running: check app_log above and read_log(log="core").'
			: 'config.enabled is false: set it to true with set_options first.';
	}
	if (seconds != null) {
		out.unconfirmed = seconds > 0
			? `Check that everything works (get_status, and ask the user when their connection could be affected), then call confirm_changes to keep the changes. Otherwise they are rolled back automatically in ${seconds} seconds; revert_changes undoes them now.`
			: 'Check that everything works, then call confirm_changes to keep the changes, or revert_changes to undo them.';
	}
	return out;
}

function tool_read_log(args, ctx) {
	const log = args.log ?? 'app';
	const count = args.lines ?? 100;
	// hidden text must not be found by searching for it either
	let lines = filter(split(shown(ctx, read_tail(LOG_PATHS[log], 2097152) ?? ''), '\n'), (x) => x != '');
	if (args.contains != null && args.contains != '') {
		const needle = lc(args.contains);
		lines = filter(lines, (x) => index(lc(x), needle) >= 0);
	}
	lines = slice(lines, -count);
	if (!length(lines)) {
		return `The ${log} log (${LOG_PATHS[log]}) has no ${args.contains ? 'matching ' : ''}lines.`;
	}
	return truncate(join('\n', lines), OUTPUT_LIMIT);
}

function tool_list_files(args, ctx) {
	const uci = open_config();
	const profile = uci.get(CONFIG, 'config', 'profile') ?? '';
	const files = [];
	function add(rel, path) {
		const stat = fs.stat(path);
		if (stat?.type != 'file') {
			return;
		}
		const entry = { path: rel, size: stat.size, modified: format_time(stat.mtime) };
		if (substr(rel, 0, 9) == 'profiles/' && profile == `file:${substr(rel, 9)}`) {
			entry.selected = true;
		} else if (substr(rel, 0, 14) == 'subscriptions/' && profile == `subscription:${replace(substr(rel, 14), /\.yaml$/, '')}`) {
			entry.selected = true;
		}
		push(files, entry);
	}
	for (let d in FILE_DIRS) {
		for (let name in sort(fs.lsdir(d.dir) ?? [])) {
			if (!match(name, /\.mcp-tmp$/)) {
				add(d.prefix + name, `${d.dir}/${name}`);
			}
		}
	}
	for (let rel in SINGLE_FILES) {
		add(rel, SINGLE_FILES[rel].path);
	}
	return { base: HOME_DIR, files: files };
}

// yq functions that read other files or the environment, or evaluate strings as expressions
const QUERY_FORBIDDEN = /(^|[^A-Za-z0-9_])(load[A-Za-z0-9_]*|strload|eval|env|strenv|envsubst|system)([^A-Za-z0-9_]|$)|\$ENV/;

// newer versions of yq can turn these functions off as well
let yq_guard = null;

function query_file(query, path) {
	if (yq_guard == null) {
		yq_guard = index(run('yq --help').output, '--security-disable-file-ops') >= 0 ? '--security-disable-env-ops --security-disable-file-ops' : '';
	}
	return run(`yq ${yq_guard} -M -o yaml ${shellquote(query)} ${shellquote(path)}`);
}

// hiding credentials means parsing the file twice
const HIDE_LIMIT = 4 * 1024 * 1024;

function tool_read_file(args, ctx) {
	const file = resolve_path(args.path, 'read');
	const stat = fs.stat(file.path);
	if (stat?.type != 'file') {
		die(`${file.rel} does not exist. Use list_files to see the available files.`);
	}
	const hidden = hides_secrets(ctx, file);
	if (hidden && stat.size > HIDE_LIMIT) {
		die(`${file.rel} is too large (${stat.size} bytes) to be shown with its credentials hidden. If you need its content, ${ALLOW_SECRETS_HINT}.`);
	}
	if (args.query != null) {
		if (trim(args.query) == '' || substr(trim(args.query), 0, 1) == '-' || match(args.query, QUERY_FORBIDDEN)) {
			die('query must be a yq expression that does not use load, eval, env or similar functions.');
		}
		const result = hidden
			? with_temp(visible_content(file).text, (path) => query_file(args.query, path))
			: query_file(args.query, file.path);
		if (result.code != 0) {
			die(`yq failed: ${trim(result.output)}`);
		}
		return truncate(trim(result.output) == '' ? '(no output)' : result.output, OUTPUT_LIMIT);
	}
	const view = hidden ? visible_content(file) : null;
	const content = view != null ? view.text : (fs.readfile(file.path) ?? '');
	if (index(content, '\0') >= 0) {
		return `${file.rel} is a binary file of ${stat.size} bytes and cannot be shown as text.`;
	}
	const lines = split(content, '\n');
	if (length(lines) > 1 && lines[length(lines) - 1] == '') {
		pop(lines);
	}
	const start = max(1, args.start_line ?? 1);
	const count = args.max_lines ?? 400;
	const end = min(length(lines), start + count - 1);
	let text = join('\n', slice(lines, start - 1, end));
	let header = `# ${file.rel}: ${length(lines) == 0 ? 'empty' : `lines ${start}-${end} of ${length(lines)}`}`;
	if (length(view?.spans)) {
		header += ' (credentials are hidden behind markers such as <hidden#1>)';
	}
	if (length(text) > OUTPUT_LIMIT) {
		text = truncate(text, OUTPUT_LIMIT);
	}
	if (end < length(lines)) {
		text += `\n# ... ${length(lines) - end} more lines: call read_file again with start_line=${end + 1}`;
	}
	return `${header}\n${text}`;
}

function tool_write_file(args, ctx) {
	const file = resolve_path(args.path, 'write');
	check_subscription_file(file);
	return changing(() => {
		const existed = fs.access(file.path) == true;
		save_file(file, args.content);
		journal_note(`write_file ${file.rel}`);
		const out = { path: file.rel, bytes: length(args.content), created: !existed };
		const notes = file_notes(open_config(), file);
		if (length(notes)) {
			out.notes = notes;
		}
		out.next = RELOAD_HINT;
		return out;
	});
}

function tool_edit_file(args, ctx) {
	const file = resolve_path(args.path, 'write');
	if (args.old_text == '') {
		die('old_text must not be empty');
	}
	return changing(() => {
		const content = fs.readfile(file.path);
		if (content == null) {
			die(`${file.rel} does not exist.`);
		}
		if (hides_secrets(ctx, file)) {
			// the assistant wrote the edit against the text it saw: the one without the credentials
			const edit = edit_hidden(visible_content(file), content, args.old_text, args.new_text);
			if (edit.error) {
				die(edit.error);
			}
			save_file(file, edit.content, (temp) => {
				const changed = redact_file(temp, file.path);
				if (changed.error) {
					return `${file.rel} was not changed: after this edit ${changed.error}, so it could not be shown with its credentials hidden anymore.`;
				}
				if (!still_hidden(changed, edit.protect)) {
					return `${file.rel} was not changed: this edit would reveal a value that is hidden from you, for example because it renames the key of the value or a section above it. If the change is needed, ${ALLOW_SECRETS_HINT}.`;
				}
				return null;
			});
		} else {
			const first = index(content, args.old_text);
			if (first < 0) {
				die('old_text was not found in the file; read the file again and copy the exact text, including spaces and indentation.');
			}
			const rest = substr(content, first + length(args.old_text));
			if (index(rest, args.old_text) >= 0) {
				die('old_text occurs more than once; include more surrounding lines so that it is unique.');
			}
			save_file(file, substr(content, 0, first) + args.new_text + rest);
		}
		journal_note(`edit_file ${file.rel}`);
		const out = { path: file.rel, replaced: true };
		const notes = file_notes(open_config(), file);
		if (length(notes)) {
			out.notes = notes;
		}
		out.next = RELOAD_HINT;
		return out;
	});
}

function tool_delete_file(args, ctx) {
	const file = resolve_path(args.path, 'delete');
	return changing(() => {
		if (fs.stat(file.path)?.type != 'file') {
			die(`${file.rel} does not exist.`);
		}
		const uci = open_config();
		if (file.dir == PROFILES_DIR && uci.get(CONFIG, 'config', 'profile') == `file:${file.name}`) {
			die(`${file.rel} is the selected profile (config.profile); select another profile first.`);
		}
		const warnings = [];
		for (let s in sections_of(uci, 'rule_provider')) {
			if (s.file_path == file.path) {
				push(warnings, `Rule provider "${s.name}" uses this file.`);
			}
		}
		journal_file(file.rel, file.path);
		if (!fs.unlink(file.path)) {
			die(`Failed to delete ${file.rel}: ${fs.error()}`);
		}
		journal_note(`delete_file ${file.rel}`);
		const out = { deleted: file.rel };
		if (length(warnings)) {
			out.warnings = warnings;
		}
		return out;
	});
}

function tool_update_subscription(args, ctx) {
	const uci = open_config();
	if (!match(args.name, SECTION_NAME_PATTERN) || uci.get(CONFIG, args.name) != 'subscription') {
		const names = map(sections_of(uci, 'subscription'), (x) => x['.name']);
		die(`There is no subscription named "${args.name}" (available: ${length(names) ? join(', ', names) : 'none'}).`);
	}
	fs.mkdir(LOG_DIR);
	fs.mkdir(TEMP_DIR);
	const mark = log_mark(LOG_PATHS.app);
	const before = uci.get(CONFIG, args.name, 'update');
	let warnings = [];
	let created = false;
	locked(() => {
		job_busy();
		// the file that the download replaces, for the rollback
		warnings = journal_validate();
		created = !journal_exists();
		journal_begin();
		journal_file(`subscriptions/${args.name}.yaml`, `${SUBSCRIPTIONS_DIR}/${args.name}.yaml`);
		start_job(`update subscription ${args.name}`, `${INIT_SCRIPT} update_subscription ${shellquote(args.name)}`);
	});
	const job = wait_job();
	const fresh = open_config();
	const section = resolve(fresh, args.name);
	const out = {
		finished: job.done,
		success: job.done && section.values.success == '1' && section.values.update != before,
		subscription: render(section.values, section.ref, false),
		app_log: shown(ctx, log_since(mark, 20))
	};
	locked(() => {
		if (out.success || !job.done) {
			journal_note(`update_subscription ${args.name}`);
		} else if (created) {
			journal_abandon();
		}
	});
	if (length(warnings)) {
		out.warnings = warnings;
	}
	if (!job.done) {
		out.hint = 'The download is still running; check get_status in a moment.';
	} else if (out.success && fresh.get(CONFIG, 'config', 'profile') == `subscription:${args.name}`) {
		out.next = 'This subscription is the selected profile: reload the service to use the new content.';
	}
	return out;
}

function tool_get_proxies(args, ctx) {
	const result = api('GET', '/proxies');
	if (result.status != 200) {
		die(`The core API failed: ${api_error(result)}`);
	}
	const proxies = result.data?.proxies ?? {};
	if (args.group != null) {
		const target = proxies[args.group];
		if (target == null) {
			const groups = filter(keys(proxies), (x) => proxies[x].all != null);
			die(`There is no proxy or group named "${args.group}". Groups: ${join(', ', groups)}`);
		}
		if (target.all == null) {
			return { name: args.group, type: target.type, alive: target.alive, udp: target.udp, delay: last_delay(target) };
		}
		const members = [];
		for (let name in target.all) {
			const member = proxies[name];
			push(members, { name: name, type: member?.type, alive: member?.alive, delay: last_delay(member) });
		}
		return { name: args.group, type: target.type, now: target.now, members: members };
	}
	const order = [ ...(proxies.GLOBAL?.all ?? []), ...keys(proxies) ];
	const seen = {};
	const groups = [];
	let count = 0;
	for (let name in order) {
		const proxy = proxies[name];
		if (seen[name] || proxy == null) {
			continue;
		}
		seen[name] = true;
		if (proxy.all == null) {
			count++;
			continue;
		}
		const group = { name: name, type: proxy.type, now: proxy.now, size: length(proxy.all) };
		group.members = slice(proxy.all, 0, 30);
		if (length(proxy.all) > 30) {
			group.more_members = length(proxy.all) - 30;
		}
		push(groups, group);
	}
	let mode = null;
	try {
		mode = api('GET', '/configs').data?.mode;
	} catch (e) {
	}
	return {
		mode: mode,
		groups: groups,
		proxy_count: count,
		hint: 'Pass group to see the type and last delay of every member. select_proxy switches Selector groups; on URLTest and Fallback groups it pins a member until mihomo_api(method="DELETE", path="/proxies/<group>") unpins it.'
	};
}

function tool_select_proxy(args, ctx) {
	const path = `/proxies/${urlencode(args.group)}`;
	return changing(() => {
		const before = api('GET', path);
		if (before.status != 200) {
			die(`There is no proxy group named "${args.group}" (${api_error(before)}). Use get_proxies to list the groups.`);
		}
		const result = api('PUT', path, null, { name: args.proxy });
		if (result.status != 204 && result.status != 200) {
			die(`Selecting "${args.proxy}" in "${args.group}" failed (${api_error(result)}). Use get_proxies to check the group type and member names.`);
		}
		// what the group used before, for the rollback: a group that chooses by itself is released again
		const old = before.data ?? {};
		const automatic = index([ 'URLTest', 'Fallback' ], old.type) >= 0;
		const pinned = (old.fixed ?? '') != '';
		const uci = open_config();
		const out = {
			group: args.group,
			now: api('GET', path).data?.now,
			note: uci.get(CONFIG, 'mixin', 'selection_cache') == '0'
				? 'mixin.selection_cache is false: the selection resets when the core restarts.'
				: 'Applied immediately; existing connections keep their old route until they reconnect.'
		};
		if (automatic) {
			out.pinned = args.proxy;
			if (out.now != args.proxy) {
				out.note += ` The group keeps using "${out.now}" as long as "${args.proxy}" fails its health check.`;
			}
		}
		if (automatic ? (pinned && old.fixed == args.proxy) : old.now == args.proxy) {
			// nothing changed
			journal_abandon();
			return out;
		}
		journal_selection(automatic ? { group: args.group, name: old.fixed, pinned: pinned } : { group: args.group, name: old.now });
		journal_note(`select_proxy ${args.group}: ${automatic && !pinned ? 'automatic' : (automatic ? old.fixed : old.now)} -> ${args.proxy}`, 'live');
		const seconds = journal_arm();
		out.unconfirmed = seconds > 0
			? `Check that connections still work, then call confirm_changes to keep the selection. Otherwise it is rolled back automatically in ${seconds} seconds; revert_changes undoes it now.`
			: 'Check that connections still work, then call confirm_changes to keep the selection, or revert_changes to undo it.';
		return out;
	});
}

function tool_test_delay(args, ctx) {
	const url = args.url ?? 'https://www.gstatic.com/generate_204';
	const timeout = args.timeout ?? 5000;
	const list = api('GET', '/proxies');
	if (list.status != 200) {
		die(`The core API failed: ${api_error(list)}`);
	}
	const proxies = list.data?.proxies ?? {};
	const target = proxies[args.name];
	if (target == null) {
		die(`There is no proxy or group named "${args.name}". Use get_proxies to list them.`);
	}
	const query = { url: url, timeout: sprintf('%d', timeout) };
	if (target.all != null) {
		const result = api('GET', `/group/${urlencode(args.name)}/delay`, query, null, int(timeout / 1000) + 30);
		if (result.status == 504) {
			// every member timed out
			return { group: args.name, url: url, results: [], failed: target.all };
		}
		if (result.status != 200) {
			die(`Testing failed (${api_error(result)}).`);
		}
		const results = [];
		const failed = [];
		for (let name in target.all) {
			const delay = (result.data ?? {})[name];
			if (delay > 0) {
				push(results, { name: name, delay: delay });
			} else {
				push(failed, name);
			}
		}
		return {
			group: args.name,
			url: url,
			results: sort(results, (a, b) => a.delay - b.delay),
			failed: failed
		};
	}
	const result = api('GET', `/proxies/${urlencode(args.name)}/delay`, query, null, int(timeout / 1000) + 10);
	if (result.status == 200) {
		return { name: args.name, url: url, delay: result.data?.delay };
	}
	return { name: args.name, url: url, delay: null, error: api_error(result) };
}

// The endpoint that a path leads to, however it is spelled: without the query, with the escapes
// decoded, the slashes merged and in lower case.
function api_endpoint(path) {
	let endpoint = split(path, '?')[0];
	endpoint = replace(endpoint, /%[0-9A-Fa-f][0-9A-Fa-f]/g, (escape) => chr(hex(substr(escape, 1))));
	endpoint = lc(replace(endpoint, /\/+/g, '/'));
	return length(endpoint) > 1 ? rtrim(endpoint, '/') : endpoint;
}

// what PATCH /configs may change on the running core
const PATCHABLE_CONFIGS = [ 'mode', 'log-level', 'ipv6', 'sniffing', 'tcp-concurrent', 'find-process-mode', 'unified-delay' ];

function tool_mihomo_api(args, ctx) {
	const method = uc(args.method);
	if (ctx.read_only && method != 'GET') {
		die('Only GET requests are allowed in read-only mode.');
	}
	// curl drops what follows a "#", so the checks below would see another path than the core
	if (substr(args.path, 0, 1) != '/' || match(args.path, /[[:space:]#]/) || has_control(args.path)) {
		die('path must start with "/" and must not contain spaces or "#"; pass query parameters in query.');
	}
	const endpoint = api_endpoint(args.path);
	if (has_control(endpoint) || match(`${endpoint}/`, /\/\.\.?\//)) {
		die('path must not contain "." or ".." segments.');
	}
	if (match(endpoint, /^\/(logs|traffic|memory)(\/|$)/)) {
		die(`${args.path} is a streaming endpoint; use read_log(log="core") for logs.`);
	}
	if (endpoint == '/upgrade' || endpoint == '/upgrade/core') {
		die('This endpoint replaces the core binary, which belongs to the package manager of OpenWrt: tell the user to update the mihomo and nikki packages instead. /upgrade/ui and /upgrade/geo are fine.');
	}
	if (endpoint == '/restart') {
		die('This endpoint restarts the core behind the back of the service; use service_control(action="restart") instead.');
	}
	if (endpoint == '/configs' && method == 'PUT') {
		die('PUT /configs loads another profile into the core behind the back of the service, which no longer matches the transparent proxy then: change the configuration with set_options or edit_file and use service_control(action="reload") instead.');
	}
	if (endpoint == '/configs' && method == 'PATCH') {
		// the ports, the listeners and the TUN device have to stay what the transparent proxy and
		// the firewall were set up for
		const others = filter(keys(args.body ?? {}), (key) => index(PATCHABLE_CONFIGS, key) < 0);
		if (length(others)) {
			die(`PATCH /configs may only change ${join(', ', PATCHABLE_CONFIGS)} of the running core, not ${join(', ', others)}: change the configuration with set_options and use service_control(action="reload") instead.`);
		}
	}
	const result = api(method, args.path, args.query, args.body, 30);
	let body = ctx.secrets ? result.data : redact_json(result.data, false);
	if (type(body) != 'string') {
		body = body == null ? '' : sprintf('%J', body);
	}
	return truncate(`HTTP ${result.status}${body != '' ? `\n${body}` : ''}`, OUTPUT_LIMIT);
}

function tool_confirm_changes(args, ctx) {
	return locked(() => {
		const state = journal_confirm();
		if (state != null) {
			return { confirmed: true, changes: map(state.operations, (x) => x.text) };
		}
		const out = { confirmed: false, note: 'There are no unconfirmed changes.' };
		const rollback = last_rollback();
		if (rollback != null) {
			out.note = rollback.skipped != null
				? 'There are no unconfirmed changes: see last_rollback for what happened to the last ones.'
				: 'There are no unconfirmed changes: the last ones were rolled back, see last_rollback. Make them again if they are still wanted.';
			out.last_rollback = rollback;
		}
		return out;
	});
}

function tool_revert_changes(args, ctx) {
	const mark = log_mark(LOG_PATHS.app);
	const id = locked(() => journal_revert());
	if (id == null) {
		const out = { reverted: false, note: 'There are no unconfirmed changes.' };
		const rollback = last_rollback();
		if (rollback != null) {
			out.last_rollback = rollback;
		}
		return out;
	}
	// the rollback runs on its own, so that it also finishes without this request
	let record = null;
	while (remaining_ms(1500) > 0) {
		record = last_rollback();
		if (record?.id == id) {
			break;
		}
		record = null;
		sleep(200);
	}
	if (record == null) {
		return { reverted: true, finished: false, app_log: shown(ctx, log_since(mark, 30)), hint: 'The rollback is still running; check get_status in a moment.' };
	}
	const out = { reverted: record.skipped == null, finished: true };
	for (let name in record) {
		if (name != 'id' && name != 'time' && name != 'reason') {
			out[name] = record[name];
		}
	}
	out.app_log = shown(ctx, log_since(mark, 30));
	return out;
}

// registry

const TYPES_ARG = {
	type: 'array',
	items: { type: 'string', enum: TYPE_NAMES },
	description: 'Only these section types (default: all).'
};

const LIST_TYPES = filter(TYPE_NAMES, (x) => TYPES[x].list && TYPES[x].addable !== false && !TYPES[x].readonly);

const SECTION_ARG = 'A single section ("config", "procd", "mixin", "proxy", "log", "core", "routing"), a subscription name, or "@type[index]" such as "@rule[0]" or "@lan_access_control[-1]".';

export const TOOLS = [
	{
		name: 'get_status',
		title: 'Get status',
		description: 'Get the state of Nikki: whether the service is enabled and running, versions, the selected profile, transparent proxy settings, the core API, subscription usage and the latest app log lines. Start here.',
		inputSchema: { type: 'object', properties: {} },
		annotations: { readOnlyHint: true, openWorldHint: false },
		handler: tool_get_status
	},
	{
		name: 'get_config',
		title: 'Get configuration',
		description: 'Read the configuration (/etc/config/nikki) grouped by section type. Single sections are objects; list types are arrays whose items carry a "section" reference like "@rule[0]" (the name for subscriptions). Unset options are omitted. Secrets are shown as "<hidden>". "notes" explains settings that are currently ignored. Use describe_config for the meaning of each option.',
		inputSchema: {
			type: 'object',
			properties: {
				types: TYPES_ARG,
				show_secrets: { type: 'boolean', description: 'Show subscription URLs, passwords and other secrets instead of "<hidden>". Only when the user needs them.' }
			}
		},
		annotations: { readOnlyHint: true, openWorldHint: false },
		handler: tool_get_config
	},
	{
		name: 'describe_config',
		title: 'Describe configuration',
		description: 'Explain the configuration schema: every section type and option with its value type, allowed values, defaults and effect. Call it before changing settings you are not sure about.',
		inputSchema: {
			type: 'object',
			properties: { types: TYPES_ARG }
		},
		annotations: { readOnlyHint: true, openWorldHint: false },
		handler: tool_describe_config
	},
	{
		name: 'set_options',
		title: 'Set options',
		description: `Set or unset options of one existing section. Only the given options change; values are validated first. Use true/false for booleans, arrays for list options (they replace the whole list) and null to unset (unset mixin options keep the profile value). Changes are saved at once and applied by service_control(action="reload").`,
		inputSchema: {
			type: 'object',
			properties: {
				section: { type: 'string', description: SECTION_ARG },
				options: { type: 'object', description: 'Options to change, for example {"dns_mode": "fake-ip", "fake_ip_filters": ["+.lan", "+.local"], "tun_mtu": null}.' }
			},
			required: [ 'section', 'options' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
		write: true,
		handler: tool_set_options
	},
	{
		name: 'add_section',
		title: 'Add section',
		description: 'Add a section of a list type. Rules and access control entries are evaluated in order (first match wins), so use index to insert at a position; the default appends. A subscription needs a name. Options without a value get their defaults (see describe_config). Saved at once; apply with service_control(action="reload").',
		inputSchema: {
			type: 'object',
			properties: {
				type: { type: 'string', enum: LIST_TYPES, description: 'Section type.' },
				options: { type: 'object', description: 'Options of the new section, for example {"type": "DOMAIN-SUFFIX", "matcher": "openai.com", "node": "Proxy"} for a rule, or {"ip": ["192.168.1.10"], "proxy": false, "dns": false} for a lan_access_control entry.' },
				name: { type: 'string', description: 'Name of a new subscription (letters, digits and "_"). Only for subscriptions.' },
				index: { type: 'integer', description: 'Position among the sections of this type: 0 = first, -1 = last (default).' }
			},
			required: [ 'type', 'options' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
		write: true,
		handler: tool_add_section
	},
	{
		name: 'delete_sections',
		title: 'Delete sections',
		description: 'Delete sections of list types, for example ["@rule[2]", "@rule[5]"] or a subscription name (its headers are deleted too). All references are resolved before deleting, so delete several sections in ONE call: indexes of later sections shift afterwards. Saved at once; apply with service_control(action="reload").',
		inputSchema: {
			type: 'object',
			properties: {
				sections: { type: 'array', items: { type: 'string' }, minItems: 1, description: 'Sections to delete.' }
			},
			required: [ 'sections' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
		write: true,
		handler: tool_delete_sections
	},
	{
		name: 'move_section',
		title: 'Move section',
		description: 'Move a section to another position among the sections of its type, e.g. to give a rule or access control entry priority. Returns the new order. Saved at once; apply with service_control(action="reload").',
		inputSchema: {
			type: 'object',
			properties: {
				section: { type: 'string', description: 'Section to move, e.g. "@rule[3]".' },
				index: { type: 'integer', description: 'New position: 0 = first, -1 = last.' }
			},
			required: [ 'section', 'index' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
		write: true,
		handler: tool_move_section
	},
	{
		name: 'service_control',
		title: 'Control service',
		description: 'Reload, restart, start or stop the Nikki service and return whether the core runs afterwards plus the app log lines written meanwhile. "reload" applies configuration changes. Before that, the profile generated from the configuration is checked with the core, and a configuration that fails is not applied; "check" only does this check. Starting does nothing while config.enabled is false. Afterwards the changes have to be confirmed with confirm_changes, see "unconfirmed" in the result. Tell the user before stopping or restarting: it interrupts proxied connections.',
		inputSchema: {
			type: 'object',
			properties: {
				action: { type: 'string', enum: [ 'reload', 'restart', 'start', 'stop', 'check' ], description: 'Action.' },
				skip_check: { type: 'boolean', description: 'Apply without checking the profile first. Only when the check itself is the problem.' }
			},
			required: [ 'action' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
		write: true,
		handler: tool_service_control
	},
	{
		name: 'confirm_changes',
		title: 'Confirm changes',
		description: 'Keep the changes made so far. Changes that were applied with service_control or select_proxy are rolled back automatically unless this is called before the countdown reported by those tools ends: a change that cuts the connection to the router could not be repaired otherwise. Call it once you have checked that the service works (get_status) and, when their connection could be affected, the user agrees that it still works.',
		inputSchema: { type: 'object', properties: {} },
		annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
		write: true,
		handler: tool_confirm_changes
	},
	{
		name: 'revert_changes',
		title: 'Revert changes',
		description: 'Undo every change that was not confirmed yet: the configuration, the files and the proxy selections return to the state before the first of them, and the service is reloaded when they had been applied. Use it when a change did not work out. get_status lists the unconfirmed changes.',
		inputSchema: { type: 'object', properties: {} },
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
		write: true,
		handler: tool_revert_changes
	},
	{
		name: 'read_log',
		title: 'Read log',
		description: 'Read the latest lines of the app log (what the service did, profile checks and errors) or the core log (output of mihomo).',
		inputSchema: {
			type: 'object',
			properties: {
				log: { type: 'string', enum: [ 'app', 'core' ], description: 'Which log (default app).' },
				lines: { type: 'integer', minimum: 1, maximum: 1000, description: 'Number of lines (default 100).' },
				contains: { type: 'string', description: 'Only lines containing this text (case-insensitive).' }
			}
		},
		annotations: { readOnlyHint: true, openWorldHint: false },
		handler: tool_read_log
	},
	{
		name: 'list_files',
		title: 'List files',
		description: 'List the files of Nikki: profiles, downloaded subscriptions, rule and proxy provider files, the mixin file and run/config.yaml (the merged profile the core runs).',
		inputSchema: { type: 'object', properties: {} },
		annotations: { readOnlyHint: true, openWorldHint: false },
		handler: tool_list_files
	},
	{
		name: 'read_file',
		title: 'Read file',
		description: `Read a file of Nikki by its path relative to /etc/nikki, e.g. "profiles/my.yaml", "mixin.yaml" or "run/config.yaml". Pass query to run a yq expression instead of reading everything, e.g. ".proxy-groups[].name" or ".rules[:20]". Long files are returned in pages. ${PATH_HELP}`,
		inputSchema: {
			type: 'object',
			properties: {
				path: { type: 'string', description: 'File path relative to /etc/nikki.' },
				query: { type: 'string', description: 'yq (v4) expression to evaluate on the file.' },
				start_line: { type: 'integer', minimum: 1, description: 'First line to return (default 1).' },
				max_lines: { type: 'integer', minimum: 1, maximum: 2000, description: 'Maximum number of lines (default 400).' }
			},
			required: [ 'path' ]
		},
		annotations: { readOnlyHint: true, openWorldHint: false },
		handler: tool_read_file
	},
	{
		name: 'write_file',
		title: 'Write file',
		description: `Create or replace a file of Nikki, e.g. a profile "profiles/<name>.yaml" or the mixin file "mixin.yaml". YAML is validated before saving. Use a profile with config.profile = "file:<name>". ${PATH_HELP}`,
		inputSchema: {
			type: 'object',
			properties: {
				path: { type: 'string', description: 'File path relative to /etc/nikki.' },
				content: { type: 'string', description: 'Complete new content.' }
			},
			required: [ 'path', 'content' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
		write: true,
		handler: tool_write_file
	},
	{
		name: 'edit_file',
		title: 'Edit file',
		description: 'Replace one exact, unique occurrence of old_text with new_text in a file of Nikki (same paths as write_file). Prefer it to write_file for small changes to large files. Where read_file shows markers of hidden values such as "<hidden#3>", copy them as they are: a marker in old_text stands for the hidden value, and the same marker in new_text keeps it.',
		inputSchema: {
			type: 'object',
			properties: {
				path: { type: 'string', description: 'File path relative to /etc/nikki.' },
				old_text: { type: 'string', description: 'Exact text to replace, including indentation.' },
				new_text: { type: 'string', description: 'Replacement text.' }
			},
			required: [ 'path', 'old_text', 'new_text' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
		write: true,
		handler: tool_edit_file
	},
	{
		name: 'delete_file',
		title: 'Delete file',
		description: 'Delete a profile file ("profiles/<name>") or a provider file ("run/providers/rule/<name>", "run/providers/proxy/<name>"). The selected profile cannot be deleted.',
		inputSchema: {
			type: 'object',
			properties: {
				path: { type: 'string', description: 'File path relative to /etc/nikki.' }
			},
			required: [ 'path' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
		write: true,
		handler: tool_delete_file
	},
	{
		name: 'update_subscription',
		title: 'Update subscription',
		description: 'Download a subscription now and refresh its usage and expiry info. If it is the selected profile, reload the service afterwards to use it.',
		inputSchema: {
			type: 'object',
			properties: {
				name: { type: 'string', description: 'Subscription name.' }
			},
			required: [ 'name' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true },
		write: true,
		handler: tool_update_subscription
	},
	{
		name: 'get_proxies',
		title: 'Get proxies',
		description: 'List the proxy groups of the running core with their type, current selection and members. Pass group to get the type, availability and last delay of each member.',
		inputSchema: {
			type: 'object',
			properties: {
				group: { type: 'string', description: 'Group (or proxy) name.' }
			}
		},
		annotations: { readOnlyHint: true, openWorldHint: false },
		handler: tool_get_proxies
	},
	{
		name: 'select_proxy',
		title: 'Select proxy',
		description: 'Choose the member used by a Selector group of the running core (on URLTest and Fallback groups this pins the member). Takes effect immediately without reloading, and has to be confirmed with confirm_changes afterwards, see "unconfirmed" in the result.',
		inputSchema: {
			type: 'object',
			properties: {
				group: { type: 'string', description: 'Selector group name.' },
				proxy: { type: 'string', description: 'Name of the member to select.' }
			},
			required: [ 'group', 'proxy' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
		write: true,
		handler: tool_select_proxy
	},
	{
		name: 'test_delay',
		title: 'Test delay',
		description: 'Measure the latency of a proxy, or of every member of a group, through the running core.',
		inputSchema: {
			type: 'object',
			properties: {
				name: { type: 'string', description: 'Proxy or group name.' },
				url: { type: 'string', description: 'Test URL (default https://www.gstatic.com/generate_204).' },
				timeout: { type: 'integer', minimum: 100, maximum: 30000, description: 'Timeout in milliseconds (default 5000).' }
			},
			required: [ 'name' ]
		},
		annotations: { readOnlyHint: true, openWorldHint: true },
		handler: tool_test_delay
	},
	{
		name: 'mihomo_api',
		title: 'Call mihomo API',
		description: 'Call the REST API of the running mihomo core for what the other tools do not cover, e.g. GET /configs, PATCH /configs {"mode": "global"}, GET /rules, GET /connections, DELETE /connections, GET /dns/query?name=example.com, POST /cache/fakeip/flush, GET /providers/proxies, PUT /providers/proxies/<name>, POST /upgrade/ui. Changes made here are not saved to the configuration, and revert_changes does not undo them.',
		inputSchema: {
			type: 'object',
			properties: {
				method: { type: 'string', enum: [ 'GET', 'POST', 'PUT', 'PATCH', 'DELETE' ], description: 'HTTP method.' },
				path: { type: 'string', description: 'Path starting with "/". URL-encode names in it.' },
				query: { type: 'object', description: 'Query parameters, e.g. {"name": "example.com", "type": "A"}.' },
				body: { type: 'object', description: 'JSON body.' }
			},
			required: [ 'method', 'path' ]
		},
		annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: true },
		handler: tool_mihomo_api
	}
];

export function instructions(ctx) {
	const text = [
		'Nikki is a transparent proxy for OpenWrt built on the mihomo (Clash.Meta) core; these tools manage it on the router.',
		'On start, Nikki copies the selected profile (config.profile: a file in /etc/nikki/profiles or a subscription), merges the mixin options into it to create /etc/nikki/run/config.yaml, starts mihomo and hijacks router and LAN traffic with nftables according to the proxy section.',
		'Workflow: get_status first (read_log when something failed); get_config to see the settings and describe_config to learn the options; change them with set_options, add_section, delete_sections and move_section; changes are saved at once but only take effect after service_control(action="reload"); then check get_status and read_log again.',
		'List sections are addressed as "@type[index]" (e.g. "@rule[0]"); indexes shift after adding, deleting or moving, so read them again and delete several sections in one call.',
		'Rules and access control entries are evaluated in order; the first match wins. Unset mixin options keep the value from the profile.',
		'get_proxies, select_proxy, test_delay and mihomo_api work on the running core and act immediately.'
	];
	if (ctx.read_only) {
		push(text, 'This server is read-only: it can inspect but not change anything; tell the user to change settings in LuCI or to disable the read-only mode.');
	} else {
		push(text,
			'Changes are on probation until you confirm them. Once they are applied (service_control, select_proxy) a countdown starts, which the result reports: check that the service works and call confirm_changes, otherwise everything since the last confirmation is rolled back automatically. This protects the user when a change cuts the connection between you and the router. revert_changes undoes the unconfirmed changes at once, also those that were saved but not applied yet.',
			'If the user reaches the internet through this router, a restart or a broken configuration can interrupt the connection, including yours: make focused changes, tell the user before restarting, and verify the result.'
		);
	}
	if (!ctx.secrets) {
		push(text, `Secrets are hidden from you: subscription URLs and passwords of the configuration read "${HIDDEN}", and the credentials in profile files are replaced by markers such as "<hidden#3>". You can replace a secret with a new value, and edit_file keeps hidden values when you copy their markers. Do not ask the user for the hidden values unless you need them; they can allow reading secrets in LuCI.`);
	}
	return join('\n\n', text);
};

export function list_tools(ctx) {
	const tools = [];
	for (let tool in TOOLS) {
		if (ctx.read_only && tool.write) {
			continue;
		}
		const entry = { name: tool.name, title: tool.title, description: tool.description, inputSchema: tool.inputSchema, annotations: { title: tool.title, ...tool.annotations } };
		if (ctx.read_only && tool.name == 'mihomo_api') {
			entry.description += ' Read-only mode: only GET is allowed.';
		}
		if (tool.name == 'get_config') {
			if (ctx.secrets) {
				entry.description += ' Pass show_secrets=true to see the secrets.';
			} else {
				// the user did not allow reading secrets
				entry.inputSchema = { type: 'object', properties: { types: TYPES_ARG } };
			}
		} else if (tool.name == 'read_file') {
			entry.description += ctx.secrets
				? ' Profiles may contain proxy credentials.'
				: ' Credentials are hidden: each is replaced by a marker such as "<hidden#3>".';
		}
		push(tools, entry);
	}
	return tools;
};

export function find_tool(name, ctx) {
	for (let tool in TOOLS) {
		if (tool.name == name && !(ctx.read_only && tool.write)) {
			return tool;
		}
	}
	return null;
};

function check_value(schema, value, name) {
	const t = type(value);
	switch (schema.type) {
	case 'string':
		if (t != 'string') {
			return `${name} must be a string`;
		}
		break;
	case 'integer':
		if (t != 'int') {
			return `${name} must be an integer`;
		}
		break;
	case 'boolean':
		if (t != 'bool') {
			return `${name} must be a boolean`;
		}
		break;
	case 'object':
		if (t != 'object') {
			return `${name} must be an object`;
		}
		break;
	case 'array':
		if (t != 'array') {
			return `${name} must be an array`;
		}
		if (schema.minItems != null && length(value) < schema.minItems) {
			return `${name} must have at least ${schema.minItems} item(s)`;
		}
		for (let i = 0; i < length(value); i++) {
			const problem = check_value(schema.items, value[i], `${name}[${i}]`);
			if (problem) {
				return problem;
			}
		}
		break;
	}
	if (schema.enum != null && index(schema.enum, value) < 0) {
		return `${name} must be one of: ${join(', ', schema.enum)}`;
	}
	if (schema.minimum != null && value < schema.minimum) {
		return `${name} must be at least ${schema.minimum}`;
	}
	if (schema.maximum != null && value > schema.maximum) {
		return `${name} must be at most ${schema.maximum}`;
	}
	return null;
}

// Validate and normalize tool arguments. Returns a list of problems.
export function check_arguments(tool, args) {
	const schema = tool.inputSchema;
	const problems = [];
	for (let name in schema.required ?? []) {
		if (args[name] == null) {
			push(problems, `${name} is required`);
		}
	}
	for (let name in args) {
		const prop = schema.properties[name];
		if (prop == null) {
			const candidates = suggest(name, keys(schema.properties));
			push(problems, `unknown argument "${name}"${length(candidates) ? ` (did you mean ${join(' or ', candidates)}?)` : ''}`);
			continue;
		}
		let value = args[name];
		if (value == null) {
			continue;
		}
		// be lenient with numbers and booleans sent as strings
		if (prop.type == 'integer' && type(value) == 'string' && match(value, /^-?[0-9]+$/)) {
			value = int(value);
		} else if (prop.type == 'integer' && type(value) == 'double' && value == int(value)) {
			value = int(value);
		} else if (prop.type == 'boolean' && (value === 'true' || value === 'false')) {
			value = value === 'true';
		} else if (prop.type == 'object' && type(value) == 'string' && match(value, /^[ \t\r\n]*\{/)) {
			try {
				value = json(value);
			} catch (e) {
			}
		}
		args[name] = value;
		const problem = check_value(prop, value, name);
		if (problem) {
			push(problems, problem);
		}
	}
	return problems;
};
