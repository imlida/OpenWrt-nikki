import { readfile, writefile, popen, stat, mkdir } from 'fs';

export function shellquote(s) {
	return `'${replace(s, "'", "'\\''")}'`;
};

export function uci_bool(obj) {
	return obj == null ? null : obj == '1';
};

export function uci_int(obj) {
	return obj == null ? null : int(obj);
};

export function uci_array(obj) {
	if (obj == null) {
		return [];
	}
	if (type(obj) == 'array') {
		return uniq(obj);
	}
	return [obj];
};

export function trim_all(obj) {
	if (obj == null) {
		return null;
	}
	if (type(obj) == 'string') {
		if (length(obj) == 0) {
			return null;
		}
		return obj;
	}
	if (type(obj) == 'array') {
		if (length(obj) == 0) {
			return null;
		}
		return obj;
	}
	if (type(obj) == 'object') {
		const obj_keys = keys(obj);
		for (let key in obj_keys) {
			obj[key] = trim_all(obj[key]);
			if (obj[key] == null) {
				delete obj[key];
			}
		}
		if (length(keys(obj)) == 0) {
			return null;
		}
		return obj;
	}
	return obj;
};

export function get_cgroups_version() {
	return system('mount | grep -q -w "^cgroup"') == 0 ? 1 : 2;
};

export function get_users() {
	return map(split(readfile('/etc/passwd'), '\n'), (x) => split(x, ':')[0]);
};

export function get_groups() {
	return map(split(readfile('/etc/group'), '\n'), (x) => split(x, ':')[0]);
};

export function get_cgroups() {
	const result = [];
	if (get_cgroups_version() == 2) {
		const cgroup_path = '/sys/fs/cgroup/';
		const process = popen(`find ${cgroup_path} -type d -mindepth 1`);
		if (process) {
			for (let line = process.read('line'); length(line); line = process.read('line')) {
				push(result, substr(trim(line), length(cgroup_path)));
			}
		}
	}
	return result;
};

export function load_profile() {
	let result = {};
	const process = popen('yq -M -p yaml -o json /etc/nikki/run/config.yaml');
	if (process) {
		result = json(process.read('all'));
		process.close();
	}
	return result;
};

// What the service found out about the profile in use (written on start, see nikki.init).
export function load_facts() {
	try {
		return json(readfile('/var/run/nikki/facts.json')) ?? {};
	} catch (e) {
		return {};
	}
};

// The version of an installed package, from the database of opkg or apk.
export function package_version(name) {
	for (let line in split(readfile(`/usr/lib/opkg/info/${name}.control`) ?? '', '\n')) {
		if (substr(line, 0, 8) == 'Version:') {
			return trim(substr(line, 8));
		}
	}
	for (let entry in split(readfile('/lib/apk/db/installed') ?? '', '\n\n')) {
		let package_name = null;
		let version = null;
		for (let line in split(entry, '\n')) {
			if (substr(line, 0, 2) == 'P:') {
				package_name = substr(line, 2);
			} else if (substr(line, 0, 2) == 'V:') {
				version = substr(line, 2);
			}
		}
		if (package_name == name && version) {
			return version;
		}
	}
	return null;
};

// The version of the core. Starting it takes a while on a small router, so the answer is kept
// until the binary changes.
export function core_version() {
	const binary = stat('/usr/bin/mihomo');
	if (binary == null) {
		return null;
	}
	const stamp = `${binary.inode}:${binary.size}:${binary.mtime}`;
	const cache = '/var/run/nikki/core_version';
	const cached = split(readfile(cache) ?? '', '\n');
	if (cached[0] == stamp && length(cached[1])) {
		return cached[1];
	}
	const process = popen('/usr/bin/mihomo -v 2> /dev/null');
	const output = process ? (process.read('all') ?? '') : '';
	if (process) {
		process.close();
	}
	// "Mihomo Meta v1.19.0 linux arm64 with go1.23.0 ..."
	const version = split(split(output, '\n')[0], ' ')[2];
	if (length(version)) {
		mkdir('/var/run/nikki', 0700);
		writefile(cache, `${stamp}\n${version}\n`);
	}
	return version;
};
