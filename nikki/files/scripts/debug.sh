#!/bin/sh

# Debug information for an issue report, in Markdown. It only reads: the service is neither
# started nor stopped, and nothing is changed. Credentials, subscription addresses, proxy servers,
# the paths of DNS servers and the addresses of LAN clients are masked.

. "$IPKG_INSTROOT/etc/nikki/scripts/include.sh"

# a section of the report: the standard input in a code block
block() {
	printf '## %s\n```%s\n' "$1" "$2"
	cat
	printf '```\n'
}

# the addresses of LAN clients in rules and logs
mask_clients() {
	sed -E \
		-e 's/([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}/*/g' \
		-e 's/(ip6? saddr) \{[^}]*\}/\1 { * }/g' \
		-e 's/(ip6? saddr) [0-9A-Fa-f.:\/]+/\1 */g'
}

# of an address only the scheme and the host are kept: its user and its path may be a credential
mask_urls() {
	sed -E 's#([A-Za-z][A-Za-z0-9+.-]*)://([^/ @"]*@)?([^/ "?#]*)[^ "]*#\1://\3/*#g'
}

route_table() {
	uci -q get "nikki.routing.$1" || echo "$2"
}

echo "# Nikki Debug Info"

block "system" "shell" < /etc/openwrt_release

uname -a | block "kernel"

{
	if [ -x "/bin/opkg" ]; then
		opkg list-installed "nikki"
		opkg list-installed "luci-app-nikki"
		opkg list-installed "mihomo*"
	elif [ -x "/usr/bin/apk" ]; then
		apk list -I "nikki"
		apk list -I "luci-app-nikki"
		apk list -I "mihomo*"
	fi
	if [ -x "/usr/bin/mihomo" ]; then
		/usr/bin/mihomo -v 2>&1
	fi
} | block "application"

ucode -S -e '
import { cursor } from "uci";
import { TYPES } from "/etc/nikki/ucode/mcp/schema.uc";

const uci = cursor();
const config = uci.get_all("nikki") ?? {};
const result = {};

function mask(value) {
	return type(value) == "array" ? map(value, () => "*") : "*";
}

// of an address only the scheme and the host are kept
function host_only(value) {
	if (type(value) == "array") {
		return map(value, host_only);
	}
	if (type(value) != "string") {
		return value;
	}
	return replace(value, /([A-Za-z][A-Za-z0-9+.-]*):\/\/([^\/ @]*@)?([^\/ ?#]*)[^ ]*/g, (all, scheme, user, host) => `${scheme}://${host}/*`);
}

// options with the addresses of DNS servers
const NAMESERVERS = { nameserver: true, nameserver_policy: true, proxy_server_nameserver_policy: true };

for (let name in config) {
	const section = config[name];
	const section_type = section[".type"];
	if (section_type == "status" || section_type == "editor" || section_type == "log") {
		continue;
	}
	const options = TYPES[section_type]?.options ?? {};
	const out = {};
	for (let key in section) {
		if (substr(key, 0, 1) == ".") {
			continue;
		}
		let value = section[key];
		if (options[key]?.secret) {
			value = mask(value);
		} else if (section_type == "lan_access_control" && (key == "ip" || key == "ip6" || key == "mac")) {
			value = mask(value);
		} else if (NAMESERVERS[section_type] && key == "nameserver") {
			value = host_only(value);
		} else if (type(value) == "string" && index(value, "-----BEGIN") >= 0) {
			// a key or a certificate itself instead of its path
			value = "*";
		}
		out[key] = value;
	}
	result[section_type] ??= [];
	push(result[section_type], out);
}
print(result, "\n");
' | block "config" "json"

ucode -S -e '
import { popen } from "fs";

// keys whose values are credentials wherever they appear
const SECRET_KEY = /pass(word|wd|phrase)|secret|token|private|credential|psk|auth|uuid|^key$|-key$|^users$/;

// keys of a proxy that tell how it works, but neither where it is nor how to log in to it
const PROXY_KEYS = {};
for (let key in [
	"name", "type", "udp", "network", "tls", "cipher", "alpn", "skip-cert-verify", "client-fingerprint", "flow",
	"packet-encoding", "xudp", "ip-version", "dialer-proxy", "interface-name", "routing-mark", "tfo", "mptcp",
	"udp-over-tcp", "udp-over-tcp-version", "plugin", "version", "congestion-controller", "udp-relay-mode",
	"reduce-rtt", "up", "down", "fast-open", "disable-sni", "heartbeat-interval", "request-timeout"
]) {
	PROXY_KEYS[key] = true;
}

function proxy(value) {
	if (type(value) != "object") {
		return "*";
	}
	const out = {};
	for (let key in value) {
		out[key] = PROXY_KEYS[key] ? value[key] : "*";
	}
	return out;
}

function proxies(value) {
	return type(value) == "array" ? map(value, proxy) : value;
}

// of an address only the scheme and the host are kept
function host_only(value) {
	switch (type(value)) {
	case "array":
		return map(value, host_only);
	case "object":
		const out = {};
		for (let key in value) {
			out[host_only(key)] = host_only(value[key]);
		}
		return out;
	case "string":
		return replace(value, /([A-Za-z][A-Za-z0-9+.-]*):\/\/([^\/ @]*@)?([^\/ ?#]*)[^ ]*/g, (all, scheme, user, host) => `${scheme}://${host}/*`);
	default:
		return value;
	}
}

function hide_secrets(value) {
	switch (type(value)) {
	case "array":
		return map(value, hide_secrets);
	case "object":
		const out = {};
		for (let key in value) {
			out[key] = match(lc(key), SECRET_KEY) ? "*" : hide_secrets(value[key]);
		}
		return out;
	case "string":
		return index(value, "-----BEGIN") >= 0 ? "*" : value;
	default:
		return value;
	}
}

let profile = null;
const process = popen("yq -M -p yaml -o json /etc/nikki/run/config.yaml 2> /dev/null");
if (process) {
	try {
		profile = json(process.read("all"));
	} catch (e) {
		profile = null;
	}
	process.close();
}
if (type(profile) != "object") {
	print("The profile in use cannot be read.\n");
	exit(0);
}
if (exists(profile, "authentication")) {
	profile["authentication"] = [];
}
if (exists(profile, "proxies")) {
	profile["proxies"] = proxies(profile["proxies"]);
}
for (let name, provider in profile["proxy-providers"]) {
	if (type(provider) != "object") {
		continue;
	}
	if (exists(provider, "url")) {
		provider["url"] = "*";
	}
	if (exists(provider, "header")) {
		provider["header"] = "*";
	}
	if (exists(provider, "payload")) {
		provider["payload"] = proxies(provider["payload"]);
	}
	if (exists(provider, "override")) {
		provider["override"] = "*";
	}
}
for (let name, provider in profile["rule-providers"]) {
	if (type(provider) != "object") {
		continue;
	}
	if (exists(provider, "url")) {
		provider["url"] = host_only(provider["url"]);
	}
	if (exists(provider, "header")) {
		provider["header"] = "*";
	}
}
if (exists(profile, "dns")) {
	profile["dns"] = host_only(profile["dns"]);
}
print(hide_secrets(profile), "\n");
' | block "profile" "json"

{
	ip rule list
} | block "ip rule"

{
	echo "TPROXY:"
	ip route list table "$(route_table tproxy_route_table 80)"
	echo
	echo "TUN:"
	ip route list table "$(route_table tun_route_table 81)"
} | block "ip route"

{
	ip -6 rule list
} | block "ip6 rule"

{
	echo "TPROXY:"
	ip -6 route list table "$(route_table tproxy_route_table 80)"
	echo
	echo "TUN:"
	ip -6 route list table "$(route_table tun_route_table 81)"
} | block "ip6 route"

# without the elements of the sets: the IP ranges of China are many thousands
{
	nft -t list table inet nikki 2>&1 | mask_clients
	echo
	nft list chain inet fw4 input 2>/dev/null | grep "nikki" | mask_clients
	nft list chain inet fw4 forward 2>/dev/null | grep "nikki" | mask_clients
} | block "nftables"

/etc/init.d/nikki info 2>&1 | block "service" "json"

{
	if [ -f "$HIJACKED_FLAG_PATH" ]; then
		echo "transparent proxy: set up"
	else
		echo "transparent proxy: not set up"
	fi
	for path in "$FACTS_PATH" "$RUN_PROFILE_PATH"; do
		if [ -f "$path" ]; then
			echo "$path: $(date -r "$path" "+%Y-%m-%d %H:%M:%S")"
		fi
	done
} | block "state"

# the geodata that the profile in use makes the core load: its files, and where they come from
if [ -f "$FACTS_PATH" ]; then
	ucode -S "$GEODATA_UC" "$FACTS_PATH" "$RUN_DIR" 2>&1 | mask_urls | mask_clients | block "geodata"
fi

tail -n 100 "$APP_LOG_PATH" 2> /dev/null | mask_urls | mask_clients | block "app log"
