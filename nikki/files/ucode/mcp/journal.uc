'use strict';

// Rollback journal: the state before the unconfirmed changes made through MCP.
//
// The first change of a change set saves the configuration, and every file is saved before it is
// touched. Applying the changes (service_control, select_proxy) starts a countdown: unless
// confirm_changes arrives in time, a watchdog restores the saved state. A change that cuts the
// connection between the assistant and the router could not be repaired otherwise.
//
// Everything lives in STATE_DIR, which is in RAM. While the countdown runs, the journal is kept
// on the flash as well (PERSIST_DIR): a router that restarts before the changes were confirmed,
// for example because the user power-cycled it after a change cut the connection, boots with the
// configuration from before them (journal_boot_rollback, called by the init script at boot).

import * as fs from 'fs';
import { cursor } from 'uci';
import { TYPES } from '/etc/nikki/ucode/mcp/schema.uc';
import {
	CONFIG, STATE_DIR, STAGED_PATH, INIT_SCRIPT, CLEAN_ENV,
	run, state_dir, locked, begin_call, uptime, format_time, plural, replace_file, app_log,
	job_path, running_job, claim_job, finish_job, service_state, settled_state, api, urlencode
} from '/etc/nikki/ucode/mcp/common.uc';

const PROGRAM = '/usr/bin/nikki-mcp';

const CONFIG_PATH = `/etc/config/${CONFIG}`;
const JOURNAL_DIR = `${STATE_DIR}/journal`;
const REPLACED_DIR = `${STATE_DIR}/replaced`;
const LAST_ROLLBACK_PATH = `${STATE_DIR}/last_rollback.json`;
const PERSIST_DIR = '/etc/nikki/.mcp-rollback';

const DEFAULT_TIMEOUT = 180;
const MIN_TIMEOUT = 30;

// changes that were saved but never applied are no longer undone together with newer ones after an hour
const STALE_AFTER = 3600;

function jpath(name) {
	return `${JOURNAL_DIR}/${name}`;
}

function write_atomic(path, content) {
	fs.writefile(`${path}.tmp`, content);
	fs.rename(`${path}.tmp`, path);
}

function copy_file(source, target) {
	const content = fs.readfile(source);
	return content != null && fs.writefile(target, content) != null;
}

function load() {
	const text = fs.readfile(jpath('state.json'));
	if (text == null) {
		return null;
	}
	try {
		return json(text);
	} catch (e) {
		return null;
	}
}

// the uptime at which the changes are rolled back, or null when no countdown runs
function deadline() {
	const text = trim(fs.readfile(jpath('deadline')) ?? '');
	return match(text, /^[0-9]+$/) ? int(text) : null;
}

// Copy the journal to the flash while the countdown runs. The saved copies of the configuration
// and of the files never change, so only the new ones are written; the state that names them
// comes last.
function persist() {
	const id = trim(fs.readfile(jpath('id')) ?? '');
	if (deadline() == null || id == '' || fs.stat(jpath('state.json')) == null) {
		return;
	}
	if (trim(fs.readfile(`${PERSIST_DIR}/id`) ?? '') != id) {
		run(`rm -rf ${PERSIST_DIR}`);
	}
	fs.mkdir(PERSIST_DIR, 0700);
	fs.mkdir(`${PERSIST_DIR}/files`, 0700);
	for (let name in [ 'config', 'id' ]) {
		if (fs.stat(`${PERSIST_DIR}/${name}`) == null && fs.stat(jpath(name)) != null) {
			copy_file(jpath(name), `${PERSIST_DIR}/${name}`);
		}
	}
	for (let name in (fs.lsdir(jpath('files')) ?? [])) {
		if (fs.stat(`${PERSIST_DIR}/files/${name}`) == null) {
			copy_file(jpath(`files/${name}`), `${PERSIST_DIR}/files/${name}`);
		}
	}
	write_atomic(`${PERSIST_DIR}/fingerprint`, fs.readfile(jpath('fingerprint')) ?? '');
	write_atomic(`${PERSIST_DIR}/state.json`, fs.readfile(jpath('state.json')) ?? '');
	run('sync');
}

function unpersist() {
	if (fs.stat(PERSIST_DIR) != null) {
		run(`rm -rf ${PERSIST_DIR}`);
	}
}

function save(state) {
	state.updated = uptime();
	write_atomic(jpath('state.json'), sprintf('%J', state));
	persist();
}

function new_id() {
	const random = fs.open('/dev/urandom', 'r');
	const bytes = random ? random.read(8) : null;
	if (random) {
		random.close();
	}
	return length(bytes) == 8 ? hexenc(bytes) : sprintf('%08x%08x', time(), clock(true)[1]);
}

// The configuration without the options that the service writes itself (subscription info):
// when it differs from the one of the last change, somebody else changed it.
function fingerprint() {
	const uci = cursor();
	uci.load(CONFIG);
	const sections = [];
	uci.foreach(CONFIG, null, (section) => {
		const options = TYPES[section['.type']]?.options ?? {};
		const values = {};
		for (let name in sort(keys(section))) {
			if (substr(name, 0, 1) != '.' && !options[name]?.readonly) {
				values[name] = section[name];
			}
		}
		push(sections, [ section['.type'], section['.anonymous'] ? null : section['.name'], values ]);
	});
	return sprintf('%J', sections);
}

// Seconds to wait for confirm_changes; 0 turns the automatic rollback off.
export function confirm_timeout() {
	const value = cursor().get(CONFIG, 'mcp', 'confirm_timeout');
	const seconds = (value != null && match(value, /^[0-9]+$/)) ? int(value) : DEFAULT_TIMEOUT;
	return (seconds > 0 && seconds < MIN_TIMEOUT) ? MIN_TIMEOUT : seconds;
};

// The watchdog is a shell loop, recognized by its command line. The rollback it turns into
// is not matched: the arguments of a program are not separated by spaces there.
function watchdog_pid(id) {
	const pid = trim(fs.readfile(jpath('watchdog')) ?? '');
	if (!match(pid, /^[0-9]+$/)) {
		return null;
	}
	return index(fs.readfile(`/proc/${pid}/cmdline`) ?? '', `--rollback ${id} `) >= 0 ? pid : null;
}

// Wait for the deadline, then roll back. The deadline may move meanwhile, in both directions,
// so it is looked at every few seconds. The watchdog ends by itself when the changes are
// confirmed (the journal is gone) or the countdown is stopped.
function start_watchdog(id) {
	if (watchdog_pid(id) != null) {
		return;
	}
	const script = [
		`( trap '' HUP INT`,
		'while :; do',
		`[ "$(cat ${jpath('id')} 2>/dev/null)" = "${id}" ] || exit 0`,
		`d=$(cat ${jpath('deadline')} 2>/dev/null)`,
		'[ -n "$d" ] || exit 0',
		'u=$(cut -d. -f1 /proc/uptime)',
		'[ "$u" -ge "$d" ] && break',
		'r=$((d - u))',
		'[ "$r" -gt 3 ] && r=3',
		'sleep "$r"',
		'done',
		`exec ${CLEAN_ENV} ${PROGRAM} --rollback ${id} timeout ) >/dev/null 2>&1 </dev/null & echo $!`
	];
	fs.writefile(jpath('watchdog'), trim(run(join('\n', script)).output));
}

function stop_watchdog(id) {
	const pid = watchdog_pid(id);
	if (pid != null) {
		run(`kill ${pid}`);
	}
}

function drop(state) {
	if (state != null) {
		stop_watchdog(state.id);
	}
	run(`rm -rf ${JOURNAL_DIR}`);
	unpersist();
}

function describe(state) {
	return plural(length(state.operations), 'unconfirmed change');
}

export function journal_exists() {
	return load() != null;
};

export function journal_armed() {
	return load() != null && deadline() != null;
};

// Shell command that marks the changes as applied: run by the job right before the service action,
// so that the mark does not depend on the request that started it.
export function applied_command() {
	return `{ [ -d ${JOURNAL_DIR} ] && touch ${jpath('applied')}; }`;
};

// Forget a change set that must not be undone anymore: somebody else changed the configuration
// since, or it was left unapplied for long. Call it under the lock before changing anything.
// Returns warnings for the caller.
export function journal_validate() {
	const warnings = [];
	const state = load();
	if (state == null) {
		return warnings;
	}
	const due = deadline();
	if (due != null && uptime() >= due) {
		die('The unconfirmed changes are being rolled back right now; try again in a moment.');
	}
	let stale = null;
	if (fs.readfile(jpath('fingerprint')) != fingerprint()) {
		stale = 'the configuration was changed outside of this server since then, in LuCI or with uci';
	} else if (due == null && uptime() - (state.updated ?? 0) > STALE_AFTER) {
		stale = 'older than an hour';
	}
	if (stale != null) {
		if (length(state.operations)) {
			push(warnings, `The ${describe(state)} from ${format_time(state.created)} can no longer be reverted (${stale}).`);
		}
		drop(state);
	}
	return warnings;
};

// Start a change set, or continue the current one. Call it under the lock before changing anything.
// Returns warnings for the caller.
export function journal_begin() {
	const warnings = journal_validate();
	let state = load();
	if (state == null) {
		run(`rm -rf ${JOURNAL_DIR}`);
		state_dir();
		fs.mkdir(JOURNAL_DIR, 0700);
		fs.mkdir(jpath('files'), 0700);
		if (!copy_file(CONFIG_PATH, jpath('config'))) {
			run(`rm -rf ${JOURNAL_DIR}`);
			die(`Cannot save the current configuration for the rollback: ${fs.error()}`);
		}
		if (length(fs.readfile(STAGED_PATH))) {
			copy_file(STAGED_PATH, jpath('staged'));
		}
		fs.writefile(jpath('fingerprint'), fingerprint());
		state = {
			id: new_id(),
			created: time(),
			was_running: service_state().running,
			operations: [],
			files: [],
			selections: []
		};
		fs.writefile(jpath('id'), state.id);
		save(state);
	}
	return warnings;
};

// Save a file before it is changed or deleted, once per change set.
export function journal_file(rel, path) {
	const state = load();
	if (state == null) {
		return;
	}
	for (let file in state.files) {
		if (file.path == path) {
			return;
		}
	}
	const entry = { rel: rel, path: path, existed: fs.stat(path)?.type == 'file' };
	if (entry.existed) {
		entry.copy = `files/${length(state.files)}`;
		if (!copy_file(path, jpath(entry.copy))) {
			die(`Cannot save ${rel} for the rollback: ${fs.error()}`);
		}
	}
	push(state.files, entry);
	save(state);
};

// Remember what a proxy group used before select_proxy changed it, once per change set.
export function journal_selection(selection) {
	const state = load();
	if (state == null) {
		return;
	}
	for (let known in state.selections) {
		if (known.group == selection.group) {
			return;
		}
	}
	push(state.selections, selection);
	save(state);
};

// Record a change that was made. effect tells when it takes effect: "saved" (the default) with the
// next reload, "loaded" for a service action that loads what was saved, "live" at once.
export function journal_note(text, effect) {
	const state = load();
	if (state == null) {
		return;
	}
	push(state.operations, { time: format_time(time()), text: text });
	if (effect == 'loaded') {
		state.waiting = false;
	} else if (effect != 'live') {
		state.waiting = true;
	}
	// first: saving the state copies it to the flash while the countdown runs
	fs.writefile(jpath('fingerprint'), fingerprint());
	save(state);
};

// Forget a change set in which nothing was changed, e.g. after a failed call.
// A countdown keeps it, unless it was only started for the call that failed (force).
export function journal_abandon(force) {
	const state = load();
	if (state != null && !length(state.operations) && (force || deadline() == null)) {
		drop(state);
	}
};

// Start or restart the countdown to the rollback. Returns the seconds left, 0 when there is none.
export function journal_arm(extra) {
	const state = load();
	if (state == null) {
		return 0;
	}
	const seconds = confirm_timeout();
	if (seconds == 0) {
		fs.unlink(jpath('deadline'));
		return 0;
	}
	write_atomic(jpath('deadline'), sprintf('%d\n', uptime() + seconds + (extra ?? 0)));
	start_watchdog(state.id);
	persist();
	return seconds + (extra ?? 0);
};

export function journal_disarm() {
	fs.unlink(jpath('deadline'));
	unpersist();
};

// Keep the changes: forget the saved state.
export function journal_confirm() {
	const state = load();
	if (state == null) {
		return null;
	}
	drop(state);
	fs.unlink(LAST_ROLLBACK_PATH);
	run(`rm -rf ${REPLACED_DIR}`);
	app_log(`Changes confirmed (${length(state.operations)}).`);
	return state;
};

// The unconfirmed changes for get_status and the reminders, or null.
export function journal_status() {
	const state = load();
	const due = state != null ? deadline() : null;
	// a change set without changes is one that is just being started
	if (state == null || (!length(state.operations) && due == null)) {
		return null;
	}
	const out = {
		since: format_time(state.created),
		changes: map(state.operations, (x) => x.text),
		// some of them work already: the service loaded them, or they are selections of the running core
		in_effect: fs.access(jpath('applied')) == true || length(state.selections) > 0,
		// some of them are saved only
		waiting_for_reload: state.waiting == true
	};
	if (due != null) {
		out.rollback_in_seconds = max(0, due - uptime());
		// the watchdog may have been killed
		start_watchdog(state.id);
	}
	return out;
};

export function last_rollback() {
	try {
		return json(fs.readfile(LAST_ROLLBACK_PATH));
	} catch (e) {
		return null;
	}
};

// Undo the unconfirmed changes now, in a process of its own: it must not depend on the request,
// which the web server ends when the client is gone. Call it under the lock.
// Returns the id to look for in last_rollback(), or null when there is nothing to undo.
export function journal_revert() {
	const state = load();
	if (state == null) {
		return null;
	}
	run(`( trap '' HUP INT; exec ${CLEAN_ENV} ${PROGRAM} --rollback ${state.id} requested ) >/dev/null 2>&1 </dev/null &`);
	return state.id;
};

// the state that the rollback replaces is kept, so that nothing is lost for good
function keep_replaced(state) {
	run(`rm -rf ${REPLACED_DIR}`);
	fs.mkdir(REPLACED_DIR, 0700);
	copy_file(CONFIG_PATH, `${REPLACED_DIR}/config`);
	for (let file in state.files) {
		if (fs.stat(file.path)?.type == 'file') {
			copy_file(file.path, `${REPLACED_DIR}/${replace(file.rel, /\//g, '__')}`);
		}
	}
}

// Restore the saved state from dir: the journal, or its copy on the flash at boot, where the
// changes staged with uci before the restart are gone anyway. Returns what could not be restored.
function restore(state, dir, boot) {
	const failed = [];
	const config = fs.readfile(`${dir}/config`);
	if (config == null || !replace_file(CONFIG_PATH, config, `/etc/config/.${CONFIG}.mcp-tmp`)) {
		push(failed, CONFIG_PATH);
	}
	if (!boot) {
		const staged = fs.readfile(`${dir}/staged`);
		if (staged != null) {
			fs.mkdir('/tmp/.uci', 0700);
			fs.writefile(STAGED_PATH, staged);
		} else {
			fs.unlink(STAGED_PATH);
		}
	}
	for (let file in state.files) {
		if (!file.existed) {
			fs.unlink(file.path);
			continue;
		}
		const content = fs.readfile(`${dir}/${file.copy}`);
		if (content == null || !replace_file(file.path, content)) {
			push(failed, file.rel);
		}
	}
	return failed;
}

function restore_selections(selections) {
	const restored = [];
	if (!length(selections) || !service_state().running) {
		return restored;
	}
	// the API needs a moment after a reload
	for (let i = 0; i < 30; i++) {
		try {
			api('GET', '/version', null, null, 3);
			break;
		} catch (e) {
			sleep(1000);
		}
	}
	for (let selection in selections) {
		try {
			const path = `/proxies/${urlencode(selection.group)}`;
			// a group that chooses by itself is released again unless a member was pinned before
			const result = selection.pinned === false
				? api('DELETE', path)
				: api('PUT', path, null, { name: selection.name });
			if (result.status == 204 || result.status == 200) {
				push(restored, selection.group);
			}
		} catch (e) {
		}
	}
	return restored;
}

// Restore the saved state. This is the process started by the watchdog when the changes were not
// confirmed in time (reason "timeout") or by revert_changes (reason "requested").
export function journal_rollback(id, reason) {
	let state = null;
	let skipped = null;
	let failed = [];
	let claimed = false;
	// the rollback must not get lost when somebody holds the lock for long
	const give_up = uptime() + 900;
	for (let attempt = 0; state == null; attempt++) {
		begin_call();
		let step;
		try {
			step = locked(() => {
				const current = load();
				if (current?.id != id) {
					// confirmed or reverted meanwhile
					return 'gone';
				}
				if (reason == 'timeout') {
					const due = deadline();
					if (due == null) {
						return 'gone';
					}
					if (uptime() < due) {
						// the countdown was restarted meanwhile: watch it again
						start_watchdog(id);
						return 'gone';
					}
				}
				// a service action that is still running has to finish first, within reason
				if (running_job() != null && attempt < 180) {
					return 'wait';
				}
				current.applied = fs.access(jpath('applied')) == true;
				if (fs.readfile(jpath('fingerprint')) != fingerprint()) {
					skipped = 'the configuration was changed outside of MCP (in LuCI or with uci) after these changes, so they are kept';
				} else {
					if (current.applied) {
						claim_job('rollback');
						claimed = true;
					}
					app_log(reason == 'timeout'
						? `The changes were not confirmed in time: rolling back (${length(current.operations)}).`
						: `Reverting the unconfirmed changes (${length(current.operations)}).`);
					keep_replaced(current);
					failed = restore(current, JOURNAL_DIR, false);
				}
				drop(current);
				state = current;
				return 'done';
			});
		} catch (e) {
			if (uptime() >= give_up) {
				app_log(`The unconfirmed changes could not be rolled back: ${e.message}`);
				return;
			}
			step = 'wait';
		}
		if (step == 'gone') {
			return;
		}
		if (step == 'wait') {
			sleep(1000);
		}
	}
	const record = {
		id: id,
		time: format_time(time()),
		reason: reason == 'timeout' ? 'not confirmed in time' : 'requested',
		changes: map(state.operations, (x) => x.text)
	};
	if (skipped != null) {
		record.skipped = skipped;
		app_log(`Rollback skipped: ${skipped}.`);
	} else {
		let code = 0;
		if (state.applied) {
			// back to what ran before: the previous configuration, or no service at all
			record.service_action = state.was_running ? 'reload' : 'stop';
			code = run(`${CLEAN_ENV} ${INIT_SCRIPT} ${record.service_action} > ${job_path('rollback_output')} 2>&1`).code;
		}
		const restored = restore_selections(state.selections);
		if (length(restored)) {
			record.selections_restored = restored;
		}
		if (length(failed)) {
			record.failed = failed;
		}
		record.running = (state.applied ? settled_state(state.was_running) : service_state()).running;
		record.replaced_state = REPLACED_DIR;
		// said in full once more: reloading may have cleared the log (log.clear_at_stop)
		const count = length(state.operations);
		app_log((reason == 'timeout'
			? `Rolled back ${plural(count, 'change')} that ${count == 1 ? 'was' : 'were'} not confirmed in time.`
			: `Reverted ${plural(count, 'unconfirmed change')}.`)
			+ (length(failed) ? ` Could not restore: ${join(', ', failed)}.` : ''));
		if (claimed) {
			finish_job(code, fs.readfile(job_path('rollback_output')));
		}
		fs.unlink(job_path('rollback_output'));
	}
	write_atomic(LAST_ROLLBACK_PATH, sprintf('%J', record));
};

// At boot, before the service starts: the changes that were not confirmed before the router
// restarted are rolled back. The service starts with the restored configuration afterwards.
export function journal_boot_rollback() {
	if (fs.stat(PERSIST_DIR) == null) {
		return;
	}
	// in RAM: nothing is there yet at boot, as a rule
	state_dir();
	let state = null;
	try {
		state = json(fs.readfile(`${PERSIST_DIR}/state.json`));
	} catch (e) {
		state = null;
	}
	const record = {
		id: state?.id,
		time: format_time(time()),
		reason: 'not confirmed before the router restarted',
		changes: map(state?.operations ?? [], (x) => x.text)
	};
	if (type(state) != 'object' || fs.stat(`${PERSIST_DIR}/config`) == null) {
		record.skipped = 'the saved state is incomplete';
	} else if (fs.readfile(`${PERSIST_DIR}/fingerprint`) != fingerprint()) {
		record.skipped = 'the configuration was changed outside of MCP (in LuCI or with uci) after these changes, so they are kept';
	} else {
		keep_replaced(state);
		const failed = restore(state, PERSIST_DIR, true);
		if (length(failed)) {
			record.failed = failed;
		}
		if (length(state.selections)) {
			// the core is not running yet
			record.selections_not_restored = map(state.selections, (x) => x.group);
		}
		record.replaced_state = REPLACED_DIR;
	}
	const count = length(record.changes);
	if (record.skipped != null) {
		app_log(`Rollback at boot skipped: ${record.skipped}.`);
	} else {
		app_log(`Rolled back ${plural(count, 'change')} that ${count == 1 ? 'was' : 'were'} not confirmed before the router restarted.`
			+ (length(record.failed) ? ` Could not restore: ${join(', ', record.failed)}.` : ''));
	}
	write_atomic(LAST_ROLLBACK_PATH, sprintf('%J', record));
	// where /tmp survives a restart, as in a container, the journal in RAM is still there without its
	// watchdog: the next change would fail on its passed deadline, and its rollback would follow this one
	if (state?.id != null && trim(fs.readfile(jpath('id')) ?? '') == state.id) {
		run(`rm -rf ${JOURNAL_DIR}`);
	}
	unpersist();
};
