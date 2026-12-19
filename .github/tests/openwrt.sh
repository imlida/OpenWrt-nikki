#!/bin/sh
# Tests of nikki and luci-app-nikki on an OpenWrt router. A container started with /sbin/init,
# NET_ADMIN, NET_RAW and /dev/net/tun is enough; the transparent proxy itself is not exercised,
# only what the service sets up for it.
#
# The packages have to be installed (for their dependencies and the core); the files of the
# repository are copied over them first. The configuration of nikki is replaced while the tests
# run and restored afterwards.
#
# usage: openwrt.sh <repository> [suite...]
#   suites: render life subscription luci mcp (all of them by default)

REPO=$(cd "${1:?usage: openwrt.sh <repository> [suite...]}" && pwd) || exit 1
shift
SUITES="${*:-render life subscription luci mcp}"
TESTS="$REPO/.github/tests"
FIXTURES="$TESTS/fixtures"
WORK=/tmp/nikki-test
TOKEN=nikki-test-token-0123456789

PASS=0
FAIL=0
FAILED=

ok() {
	PASS=$((PASS + 1))
	echo "  ok   $1"
}

bad() {
	FAIL=$((FAIL + 1))
	FAILED="$FAILED
  $1"
	echo "  FAIL $1"
}

# check <description> <shell condition> [command that shows why it failed]
check() {
	if eval "$2"; then
		ok "$1"
	else
		bad "$1 [$2]"
		if [ -n "$3" ]; then
			eval "$3" 2>&1 | sed 's/^/       | /'
		fi
	fi
}

section() {
	echo
	echo "== $*"
}

# wait_for <seconds> <shell condition>
wait_for() {
	local i=0
	while [ "$i" -lt "$1" ]; do
		eval "$2" && return 0
		sleep 1
		i=$((i + 1))
	done
	eval "$2"
}

service_state() {
	ubus call service list '{"name":"nikki"}' 2> /dev/null
}

core_pid() {
	service_state | jsonfilter -q -e '@.nikki.instances.nikki.pid'
}

watchdog_pid() {
	service_state | jsonfilter -q -e '@.nikki.instances.watchdog.pid'
}

wait_core() {
	wait_for 30 core_running
}

has_table() {
	nft list table inet nikki > /dev/null 2>&1
}

fw4_rules() {
	nft list chain inet fw4 "$1" 2> /dev/null | grep -c 'comment "nikki"'
}

# pad_rule <length>: a rule at the top of the input chain of fw4 with a comment of 1 + length characters
pad_rule() {
	nft insert rule inet fw4 input meta l4proto udp udp dport 65000 counter return comment "p$(head -c "$1" /dev/zero | tr '\0' x)"
}

remove_pad_rules() {
	local handle
	for handle in $(nft -a list chain inet fw4 input | sed -n 's/.*comment "px*" # handle \([0-9]*\)$/\1/p'); do
		nft delete rule inet fw4 input handle "$handle"
	done
}

# the rules of nikki in fw4 and the routing rules, for a failed check
rules_now() {
	nft -a list chain inet fw4 input 2>&1 | grep -E 'nikki|rror'
	nft -a list chain inet fw4 forward 2>&1 | grep -E 'nikki|rror'
	ip -4 rule list | grep -E 'lookup (80|81)'
	ip -6 rule list | grep -E 'lookup (80|81)'
}

# ip_rules <4|6> <table>
ip_rules() {
	ip -"$1" rule list | grep -c "lookup $2"
}

cron_lines() {
	grep -c "#nikki" /etc/crontabs/root 2> /dev/null
}

log_has() {
	grep -q -F -- "$1" "$APP_LOG_PATH"
}

mtime() {
	date -r "$1" +%s
}

# jr <expression>: a value of the JSON in $result
jr() {
	jsonfilter -q -s "$result" -e "$1"
}

reset_config() {
	cp "$WORK/base.conf" /etc/config/nikki
	cp "$WORK/mixin.yaml" /etc/nikki/mixin.yaml
}

# what a router with the transparent proxy in the default modes looks like
running_state() {
	check "core runs" "core_running"
	check "watchdog runs" "[ -n \"\$(watchdog_pid)\" ]"
	check "nft table" "has_table"
	check "hijacked flag" "[ -f \"\$HIJACKED_FLAG_PATH\" ]"
	check "started flag" "[ -f \"\$STARTED_FLAG_PATH\" ]"
	check "facts" "[ -s \"\$FACTS_PATH\" ]"
	check "one IPv4 rule for TUN" "[ \$(ip_rules 4 81) = 1 ]" rules_now
	check "one IPv6 rule for TUN" "[ \$(ip_rules 6 81) = 1 ]" rules_now
	check "one fw4 input rule" "[ \$(fw4_rules input) = 1 ]" rules_now
	check "two fw4 forward rules" "[ \$(fw4_rules forward) = 2 ]" rules_now
	check "TUN route" "ip route show table 81 | grep -q 'dev nikki'"
}

stopped_state() {
	check "core stopped" "! core_running"
	check "no watchdog" "[ -z \"\$(watchdog_pid)\" ]"
	check "no nft table" "! has_table"
	check "no hijacked flag" "[ ! -f \"\$HIJACKED_FLAG_PATH\" ]"
	check "no IPv4 rules" "[ \$(ip_rules 4 81) = 0 ] && [ \$(ip_rules 4 80) = 0 ]" rules_now
	check "no IPv6 rules" "[ \$(ip_rules 6 81) = 0 ] && [ \$(ip_rules 6 80) = 0 ]" rules_now
	check "no fw4 rules" "[ \$(fw4_rules input) = 0 ] && [ \$(fw4_rules forward) = 0 ]" rules_now
	check "no TUN route" "[ -z \"\$(ip route show table 81)\" ]"
}

# Copy the files of the repository over the installed packages.
deploy() {
	local files="$REPO/nikki/files"
	local luci="$REPO/luci-app-nikki"
	mkdir -p /etc/nikki/ucode/mcp /etc/nikki/scripts /etc/nikki/nftables /etc/nikki/profiles \
		/etc/nikki/subscriptions /etc/nikki/run/providers/rule /etc/nikki/run/providers/proxy
	cp "$files/nikki.init" /etc/init.d/nikki
	cp "$files/nikki.hotplug.net" /etc/hotplug.d/net/99-nikki
	cp "$files/nikki-mcp" /usr/bin/nikki-mcp
	cp "$files"/scripts/*.sh /etc/nikki/scripts/
	cp "$files"/ucode/*.uc "$files"/ucode/*.ut /etc/nikki/ucode/
	cp "$files"/ucode/mcp/*.uc /etc/nikki/ucode/mcp/
	cp "$files"/nftables/*.nft /etc/nikki/nftables/
	chmod 755 /etc/init.d/nikki /etc/hotplug.d/net/99-nikki /usr/bin/nikki-mcp \
		/etc/nikki/scripts/firewall_include.sh /etc/nikki/scripts/debug.sh /etc/nikki/scripts/watchdog.sh
	chmod 644 /etc/nikki/scripts/include.sh /etc/nikki/ucode/*.u* /etc/nikki/ucode/mcp/*.uc
	if [ -d /www/cgi-bin ]; then
		ln -sf /usr/bin/nikki-mcp /www/cgi-bin/nikki-mcp
	fi
	if [ -d /usr/share/rpcd/ucode ]; then
		cp "$luci/root/usr/share/rpcd/ucode/luci.nikki" /usr/share/rpcd/ucode/luci.nikki
		cp "$luci/root/usr/share/rpcd/acl.d/luci-app-nikki.json" /usr/share/rpcd/acl.d/luci-app-nikki.json
		mkdir -p /www/luci-static/resources/tools /www/luci-static/resources/view/nikki
		cp "$luci/htdocs/luci-static/resources/tools/nikki.js" /www/luci-static/resources/tools/nikki.js
		cp "$luci"/htdocs/luci-static/resources/view/nikki/*.js /www/luci-static/resources/view/nikki/
		/etc/init.d/rpcd restart
		wait_for 10 "ubus list luci.nikki > /dev/null 2>&1"
	fi
}

# The configuration of a new installation, with the profiles of the tests.
setup() {
	# a service that runs now is started again at the end
	WAS_RUNNING=$(core_pid)
	/etc/init.d/nikki stop > /dev/null 2>&1
	rm -rf "$WORK"
	mkdir -p "$WORK/original"
	cp /etc/config/nikki "$WORK/original/nikki.conf" 2> /dev/null
	cp /etc/nikki/mixin.yaml "$WORK/original/mixin.yaml" 2> /dev/null
	deploy
	. /etc/nikki/scripts/include.sh
	cp "$REPO/nikki/files/nikki.conf" /etc/config/nikki
	cp "$REPO/nikki/files/mixin.yaml" /etc/nikki/mixin.yaml
	(. "$REPO/nikki/files/uci-defaults/init.sh")
	(. "$REPO/nikki/files/uci-defaults/migrate.sh")
	(. "$REPO/nikki/files/uci-defaults/firewall.sh")
	cp "$FIXTURES/profile.yaml" /etc/nikki/profiles/nikki-test.yaml
	cp "$FIXTURES/listeners.yaml" /etc/nikki/profiles/nikki-test-listeners.yaml
	cp "$FIXTURES/minimal.yaml" /etc/nikki/profiles/nikki-test-minimal.yaml
	cp "$FIXTURES/rule-provider.yaml" /etc/nikki/run/providers/rule/nikki-test.yaml
	# a container cannot put the core into the cgroup that keeps its own traffic out of the proxy
	uci -q batch > /dev/null <<- EOF
		set nikki.config.enabled='1'
		set nikki.config.profile='file:nikki-test.yaml'
		set nikki.proxy.router_proxy='0'
		set nikki.mcp.enabled='1'
		set nikki.mcp.token='$TOKEN'
		commit nikki
	EOF
	cp /etc/config/nikki "$WORK/base.conf"
	cp /etc/nikki/mixin.yaml "$WORK/mixin.yaml"
	: > "$APP_LOG_PATH"
}

teardown() {
	/etc/init.d/nikki stop > /dev/null 2>&1
	rm -f /etc/nikki/profiles/nikki-test*.yaml /etc/nikki/run/providers/rule/nikki-test.yaml \
		/etc/nikki/subscriptions/nikkitest.yaml /www/cgi-bin/nikki-test-subscription
	rm -rf /etc/nikki/.mcp-rollback /var/run/nikki-mcp
	if [ -f "$WORK/original/nikki.conf" ]; then
		cp "$WORK/original/nikki.conf" /etc/config/nikki
	fi
	if [ -f "$WORK/original/mixin.yaml" ]; then
		cp "$WORK/original/mixin.yaml" /etc/nikki/mixin.yaml
	fi
	if [ -n "$WAS_RUNNING" ]; then
		/etc/init.d/nikki start > /dev/null 2>&1
	fi
}

# render: the profiles and nftables rules that variants of the configuration give

variant_full() {
	cat <<- 'EOF'
		set nikki.mixin.tun_dns_hijack='1'
		set nikki.mixin.fake_ip_filter='1'
		set nikki.mixin.hosts='1'
		set nikki.mixin.dns_nameserver='1'
		set nikki.mixin.dns_proxy_server_nameserver_policy='1'
		set nikki.mixin.sniffer='1'
		set nikki.mixin.sniffer_force_domain_name='1'
		add_list nikki.mixin.sniffer_force_domain_names='+.example.org'
		set nikki.mixin.sniffer_ignore_domain_name='1'
		add_list nikki.mixin.sniffer_ignore_domain_names='+.apple.com'
		set nikki.mixin.sniffer_sniff='1'
		set nikki.mixin.rule='1'
		set nikki.mixin.rule_provider='1'
		set nikki.mixin.tun_mtu='1400'
		set nikki.mixin.dns_cache_algorithm='arc'
		set nikki.mixin.unify_delay='1'
		set nikki.mixin.geoip_format='mmdb'
		set nikki.mixin.geox_update_interval='24'
		add nikki rule
		set nikki.@rule[-1].enabled='1'
		set nikki.@rule[-1].type='DOMAIN-SUFFIX'
		set nikki.@rule[-1].matcher='example.com'
		set nikki.@rule[-1].node='DIRECT'
		add nikki rule
		set nikki.@rule[-1].enabled='1'
		set nikki.@rule[-1].type='IP-CIDR'
		set nikki.@rule[-1].matcher='10.0.0.0/8'
		set nikki.@rule[-1].node='DIRECT'
		set nikki.@rule[-1].no_resolve='1'
		add nikki rule
		set nikki.@rule[-1].enabled='0'
		set nikki.@rule[-1].type='DOMAIN'
		set nikki.@rule[-1].matcher='disabled.example'
		set nikki.@rule[-1].node='REJECT'
		add nikki rule_provider
		set nikki.@rule_provider[-1].enabled='1'
		set nikki.@rule_provider[-1].name='rp_http'
		set nikki.@rule_provider[-1].type='http'
		set nikki.@rule_provider[-1].url='https://example.com/rp.mrs'
		set nikki.@rule_provider[-1].node='DIRECT'
		set nikki.@rule_provider[-1].file_size_limit='1048576'
		set nikki.@rule_provider[-1].file_format='mrs'
		set nikki.@rule_provider[-1].behavior='domain'
		set nikki.@rule_provider[-1].update_interval='86400'
		add nikki rule_provider
		set nikki.@rule_provider[-1].enabled='1'
		set nikki.@rule_provider[-1].name='rp_file'
		set nikki.@rule_provider[-1].type='file'
		set nikki.@rule_provider[-1].file_path='/etc/nikki/run/providers/rule/nikki-test.yaml'
		set nikki.@rule_provider[-1].file_format='yaml'
		set nikki.@rule_provider[-1].behavior='domain'
		add nikki proxy_server_nameserver_policy
		set nikki.@proxy_server_nameserver_policy[-1].enabled='1'
		set nikki.@proxy_server_nameserver_policy[-1].matcher='+.example.net'
		add_list nikki.@proxy_server_nameserver_policy[-1].nameserver='1.0.0.1'
		set nikki.@hosts[0].enabled='1'
		set nikki.@nameserver[1].enabled='1'
	EOF
}

variant_default() {
	echo "set nikki.config.profile='file:nikki-test.yaml'"
}

variant_mixin_file() {
	echo "set nikki.mixin.mixin_file_content='1'"
}

variant_mixin_bad() {
	variant_mixin_file
}

variant_no_proxy() {
	echo "set nikki.proxy.enabled='0'"
}

variant_core_only() {
	echo "set nikki.config.core_only='1'"
}

variant_listeners_tproxy() {
	cat <<- 'EOF'
		set nikki.config.profile='file:nikki-test-listeners.yaml'
		delete nikki.mixin.redir_port
		delete nikki.mixin.tproxy_port
		delete nikki.mixin.tun_enabled
		delete nikki.mixin.tun_device
		delete nikki.mixin.dns_mode
		delete nikki.mixin.fake_ip_range
		set nikki.proxy.tcp_mode='tproxy'
		set nikki.proxy.udp_mode='tproxy'
	EOF
}

variant_listeners_tun() {
	cat <<- 'EOF'
		set nikki.config.profile='file:nikki-test-listeners.yaml'
		delete nikki.mixin.redir_port
		delete nikki.mixin.tproxy_port
		delete nikki.mixin.tun_enabled
		delete nikki.mixin.tun_device
		set nikki.proxy.tcp_mode='tun'
		set nikki.proxy.udp_mode='tun'
	EOF
}

variant_no_dns() {
	cat <<- 'EOF'
		set nikki.config.profile='file:nikki-test-minimal.yaml'
		delete nikki.mixin.dns_enabled
		delete nikki.mixin.dns_listen
	EOF
}

variant_access_control() {
	cat <<- 'EOF'
		set nikki.proxy.bypass_china_mainland_ip='1'
		set nikki.proxy.bypass_china_mainland_ip6='1'
		set nikki.proxy.fake_ip_ping_hijack='1'
		set nikki.proxy.proxy_tcp_dport='80  443 8000-9000'
		set nikki.proxy.proxy_udp_dport='443'
		add_list nikki.proxy.bypass_fwmark='0x1'
		add_list nikki.proxy.bypass_fwmark='0x100/0xff00'
		set nikki.mixin.fake_ip6_range='fdfe:dcba:9876::1/64'
		set nikki.mixin.dns_mode='fake-ip'
		add nikki lan_access_control
		set nikki.@lan_access_control[-1].enabled='1'
		add_list nikki.@lan_access_control[-1].ip='192.168.1.100'
		add_list nikki.@lan_access_control[-1].ip6='fd00::100'
		add_list nikki.@lan_access_control[-1].mac='aa:bb:cc:dd:ee:ff'
		set nikki.@lan_access_control[-1].dns='1'
		set nikki.@lan_access_control[-1].proxy='0'
		reorder nikki.@lan_access_control[-1]=0
		add nikki router_access_control
		set nikki.@router_access_control[-1].enabled='1'
		add_list nikki.@router_access_control[-1].user='root'
		add_list nikki.@router_access_control[-1].group='root'
		add_list nikki.@router_access_control[-1].cgroup='services/dnsmasq'
		set nikki.@router_access_control[-1].dns='1'
		set nikki.@router_access_control[-1].proxy='1'
	EOF
}

variant_mixed_modes() {
	cat <<- 'EOF'
		set nikki.proxy.tcp_mode='tproxy'
		set nikki.proxy.udp_mode='tun'
		set nikki.proxy.ipv6_proxy='0'
		set nikki.proxy.ipv6_dns_hijack='0'
	EOF
}

variant_no_udp_no_dns_hijack() {
	cat <<- 'EOF'
		delete nikki.proxy.udp_mode
		set nikki.proxy.ipv4_dns_hijack='0'
		set nikki.proxy.ipv6_dns_hijack='0'
		set nikki.proxy.lan_proxy='0'
	EOF
}

# render_variant <name> <mixin file> <expected exit code of check_profile> [without proxy]
render_variant() {
	local name="$1" out="$WORK/render/$1" result
	echo " $name"
	reset_config
	variant_"$name" | uci batch > /dev/null
	uci commit nikki
	cp "$2" /etc/nikki/mixin.yaml
	rm -f "$TESTED_PROFILE_PATH" "$CHECK_FACTS_PATH"
	/etc/init.d/nikki check_profile > "$out.check" 2>&1
	result=$?
	check "$name: check_profile exits with $3" "[ $result = $3 ]"
	if [ "$result" != 0 ]; then
		return
	fi
	cp "$TESTED_PROFILE_PATH" "$out.yaml"
	cp "$CHECK_FACTS_PATH" "$out.facts.json"
	if [ -n "$4" ]; then
		# the service does not set up the transparent proxy, so the profile does not have to fit it
		return
	fi
	# the rules are rendered from the facts of the profile in use
	cp "$CHECK_FACTS_PATH" "$FACTS_PATH"
	utpl -S "$HIJACK_UT" > "$out.nft" 2> "$out.nft.err"
	check "$name: the nftables rules render" "[ -s \"$out.nft\" ] && [ ! -s \"$out.nft.err\" ]"
	check "$name: nft accepts the rules" "nft -c -f \"$out.nft\" > \"$out.nft.check\" 2>&1"
}

# yaml_is <file> <expression> <value>: the expression gives the value
yaml_is() {
	[ "$(yq -M "$2" "$1" 2> /dev/null)" = "$3" ]
}

suite_render() {
	section "render: profiles and nftables rules of variants of the configuration"
	/etc/init.d/nikki stop > /dev/null 2>&1
	mkdir -p "$WORK/render"
	local r="$WORK/render"
	render_variant default "$WORK/mixin.yaml" 0
	check "default: the TUN of the profile does not route by itself" "yaml_is $r/default.yaml '.tun.auto-route' false && yaml_is $r/default.yaml '.tun.auto-redirect' false"
	check "default: the API of the service" "yaml_is $r/default.yaml '.external-controller' '$(uci -q get nikki.mixin.api_listen)' && yaml_is $r/default.yaml '.secret' '$(uci -q get nikki.mixin.api_secret)'"
	check "default: the authentication of the service" "yaml_is $r/default.yaml '.authentication[0]' '$(uci -q get nikki.@authentication[0].username):$(uci -q get nikki.@authentication[0].password)'"
	check "default: facts of the profile" "[ \"\$(jsonfilter -i $r/default.facts.json -e '@.proxy_groups[0]')\" = Proxy ] && [ \"\$(jsonfilter -i $r/default.facts.json -e '@.tun_device')\" = nikki ]"
	render_variant full "$WORK/mixin.yaml" 0
	check "full: size-limit and interval are numbers" "yaml_is $r/full.yaml '.rule-providers.rp_http.size-limit | tag' '!!int' && yaml_is $r/full.yaml '.rule-providers.rp_http.interval | tag' '!!int'"
	check "full: rules in order, without the disabled one" "yaml_is $r/full.yaml '.rules[0]' 'DOMAIN-SUFFIX,example.com,DIRECT' && ! grep -q disabled.example $r/full.yaml"
	render_variant mixin_file "$FIXTURES/mixin.yaml" 0
	check "mixin_file: the proxies of the mixin file are added" "yaml_is $r/mixin_file.yaml '.proxies[0].name' mixin-ss"
	check "mixin_file: the options of the service win over the mixin file" "yaml_is $r/mixin_file.yaml '.log-level' '$(uci -q get nikki.mixin.log_level)'"
	render_variant mixin_bad "$FIXTURES/mixin-bad.yaml" 1
	check "mixin_bad: the reason is reported" "grep -q 'Mixin failed.' $r/mixin_bad.check"
	render_variant no_proxy "$WORK/mixin.yaml" 0 without-proxy
	render_variant core_only "$WORK/mixin.yaml" 0 without-proxy
	check "core_only: the profile is used as it is" "yaml_is $r/core_only.yaml '.tun.auto-route' true && yaml_is $r/core_only.yaml '.secret' profile-secret"
	render_variant listeners_tproxy "$WORK/mixin.yaml" 0
	check "listeners_tproxy: the port of the tproxy listener" "grep -q 'tproxy to :17892' $r/listeners_tproxy.nft"
	render_variant listeners_tun "$WORK/mixin.yaml" 0
	check "listeners_tun: the device of the TUN listener" "[ \"\$(jsonfilter -i $r/listeners_tun.facts.json -e '@.tun_device')\" = tunl0 ]"
	render_variant no_dns "$WORK/mixin.yaml" 1
	render_variant access_control "$WORK/mixin.yaml" 0
	check "access_control: ports to proxy" "grep -q 'tcp . 8000-9000' $r/access_control.nft && grep -q 'udp . 443' $r/access_control.nft"
	check "access_control: fwmark with mask" "grep -q '0x100' $r/access_control.nft"
	render_variant mixed_modes "$WORK/mixin.yaml" 0
	render_variant no_udp_no_dns_hijack "$WORK/mixin.yaml" 0
	rm -f "$FACTS_PATH" "$TESTED_PROFILE_PATH" "$CHECK_FACTS_PATH"
	reset_config
}

# life: what starting, reloading, restarting and stopping the service leaves behind

suite_life() {
	local pid m
	section "life: start, start again, reload, restart, stop"
	/etc/init.d/nikki stop > /dev/null 2>&1
	reset_config
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki start
	wait_core
	running_state
	check "the TUN device is not written to the configuration" "[ -z \"\$(uci -q get nikki.routing.tun_device)\" ]"
	check "the profile in use is only readable by root" "ls -l \"\$RUN_PROFILE_PATH\" | grep -q '^-rw-------'"
	pid=$(core_pid)
	/etc/init.d/nikki start
	sleep 1
	echo " start again:"
	running_state
	check "start again keeps the core" "[ \"\$(core_pid)\" = \"$pid\" ]"
	m=$(mtime "$RUN_PROFILE_PATH")
	sleep 1
	/etc/init.d/nikki reload
	sleep 1
	echo " reload:"
	running_state
	check "an unchanged reload keeps the core" "[ \"\$(core_pid)\" = \"$pid\" ]"
	check "an unchanged reload does not write the profile" "[ \$(mtime \"\$RUN_PROFILE_PATH\") = $m ]"
	/etc/init.d/nikki restart
	wait_core
	sleep 1
	echo " restart:"
	running_state
	check "restart replaces the core" "[ \"\$(core_pid)\" != \"$pid\" ]"
	check "restart is logged" "log_has 'Restart.'"
	/etc/init.d/nikki stop
	sleep 1
	echo " stop:"
	stopped_state
	check "no cron lines" "[ \"\$(cron_lines)\" = 0 ]"

	section "life: a broken mixin file does not stop a running core"
	reset_config
	/etc/init.d/nikki start
	wait_core
	pid=$(core_pid)
	cp "$FIXTURES/mixin-bad.yaml" /etc/nikki/mixin.yaml
	uci set nikki.mixin.mixin_file_content=1
	uci commit nikki
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki reload
	check "reload keeps the core" "[ \"\$(core_pid)\" = \"$pid\" ]"
	running_state
	check "the reason is logged" "log_has 'Mixin failed.'"
	check "keeping the core is logged" "log_has 'The running core is left as it was.'"
	/etc/init.d/nikki restart
	check "restart keeps the core" "[ \"\$(core_pid)\" = \"$pid\" ]"
	running_state
	echo " start with the broken mixin file:"
	/etc/init.d/nikki stop
	sleep 1
	/etc/init.d/nikki start
	sleep 2
	stopped_state
	check "exit is logged" "log_has 'Exit.'"

	section "life: rules that nft refuses stop the core"
	reset_config
	uci add_list nikki.proxy.bypass_dscp='nonsense'
	uci commit nikki
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki start
	sleep 3
	stopped_state
	check "the failure is logged" "log_has 'Hijack failed.'"
	check "the error of nft is logged" "grep -q 'Error' \"\$APP_LOG_PATH\""

	section "life: a TUN device that does not come up stops the core"
	reset_config
	uci set nikki.proxy.tun_timeout=4
	uci set nikki.mixin.tun_device='nikkiwaytoolongname'
	uci commit nikki
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki start
	sleep 2
	stopped_state
	check "the timeout is logged" "log_has 'Timeout, TUN device is not online.'"

	section "life: a reload of the firewall keeps the rules of the TUN device once"
	reset_config
	/etc/init.d/nikki start
	wait_core
	/etc/init.d/firewall reload > /dev/null 2>&1
	sleep 1
	check "one fw4 input rule" "[ \$(fw4_rules input) = 1 ]" rules_now
	check "two fw4 forward rules" "[ \$(fw4_rules forward) = 2 ]" rules_now
	check "the nft table is kept" "has_table"
	/etc/init.d/nikki stop
	sleep 1
	/etc/init.d/firewall reload > /dev/null 2>&1
	sleep 1
	check "no fw4 rules after stop and a reload of the firewall" "[ \$(fw4_rules input) = 0 ] && [ \$(fw4_rules forward) = 0 ]" rules_now

	section "life: the rules of nikki in fw4 are found wherever they are in the chain"
	# jsonfilter -a loses objects that cross the boundary of what it reads at once: try every offset
	local p a lost
	lost=
	p=0
	while [ "$p" -lt 254 ]; do
		a=$((p / 2))
		pad_rule "$a"
		pad_rule "$((p - a))"
		nft insert rule inet fw4 input iifname "nikki" counter accept comment "nikki"
		remove_fw4_rules
		[ "$(fw4_rules input)" = 0 ] || lost="$lost $p"
		remove_pad_rules
		p=$((p + 1))
	done
	check "removed at every offset" "[ -z \"$lost\" ]" "echo \"left at the offsets$lost\""
	# what a broken removal left must not disturb the tests that follow
	for p in $(nft -a list chain inet fw4 input | sed -n 's/.*comment "nikki" # handle \([0-9]*\)$/\1/p'); do
		nft delete rule inet fw4 input handle "$p"
	done
	check "nothing of the test is left" "! nft list chain inet fw4 input | grep -q 'comment \"px*\"'" rules_now

	section "life: a core that is killed once is restarted, and so is its TUN route"
	reset_config
	/etc/init.d/nikki start
	wait_core
	pid=$(core_pid)
	kill -9 "$pid"
	wait_for 20 "core_running && [ \"\$(core_pid)\" != \"$pid\" ]"
	check "procd restarts the core" "core_running && [ \"\$(core_pid)\" != \"$pid\" ]"
	wait_for 10 "ip route show table 81 | grep -q 'dev nikki'"
	check "the TUN route is restored" "ip route show table 81 | grep -q 'dev nikki'"
	check "the transparent proxy is kept" "has_table && [ -f \"\$HIJACKED_FLAG_PATH\" ]"

	section "life: a core that keeps crashing makes the watchdog remove the transparent proxy"
	: > "$APP_LOG_PATH"
	local n=0
	while [ "$n" -lt 10 ] && ! core_gone; do
		wait_for 10 "core_running || core_gone"
		pid=$(core_pid)
		[ -n "$pid" ] && kill -9 "$pid"
		n=$((n + 1))
		sleep 1
	done
	echo "  killed $n times"
	wait_for 30 "! has_table"
	check "procd gave up" "core_gone"
	check "the nft table is removed" "! has_table"
	check "the routing rules are removed" "[ \$(ip_rules 4 81) = 0 ] && [ \$(fw4_rules input) = 0 ]" rules_now
	check "the hijacked flag is removed" "[ ! -f \"\$HIJACKED_FLAG_PATH\" ]"
	check "the failsafe is logged" "log_has 'procd gave up restarting it.'"
	/etc/init.d/nikki restart
	wait_core
	sleep 1
	echo " restart afterwards:"
	running_state
	/etc/init.d/nikki stop

	section "life: cron"
	reset_config
	uci set nikki.config.scheduled_restart=1
	uci set nikki.config.scheduled_subscription_update=1
	uci set nikki.log.scheduled_clear=1
	uci commit nikki
	/etc/init.d/nikki start
	wait_core
	check "three cron lines" "[ \$(cron_lines) = 3 ]"
	check "the scheduled subscription update reloads" "grep -q 'update_subscriptions reload #nikki' /etc/crontabs/root"
	m=$(mtime /etc/crontabs/root)
	sleep 1
	/etc/init.d/nikki reload
	sleep 1
	check "reload does not write the crontab" "[ \$(mtime /etc/crontabs/root) = $m ]"
	/etc/init.d/nikki restart
	wait_core
	sleep 1
	check "restart does not write the crontab" "[ \$(mtime /etc/crontabs/root) = $m ]"
	check "crond runs" "pidof crond > /dev/null"
	/etc/init.d/nikki stop
	check "stop removes the cron lines" "[ \"\$(cron_lines)\" = 0 ]"

	section "life: a start right after check_profile does not test the profile again"
	reset_config
	/etc/init.d/nikki check_profile > /dev/null 2>&1
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki start
	wait_core
	check "the test is skipped" "log_has 'Test skipped'"
	check "the tested profile is removed" "[ ! -f \"\$TESTED_PROFILE_PATH\" ]"
	/etc/init.d/nikki stop

	section "life: logs over their limit keep their newest half"
	/etc/init.d/nikki stop > /dev/null 2>&1
	# a core that is still shutting down would add its last lines
	wait_for 10 "! pidof mihomo > /dev/null"
	reset_config
	uci set nikki.log.scheduled_clear_size_limit=10
	uci set nikki.log.scheduled_clear_size_limit_unit=KB
	uci commit nikki
	: > "$CORE_LOG_PATH"
	local i=0
	while [ "$i" -lt 400 ]; do
		echo "line $i of the core log, with some padding to make it longer"
		i=$((i + 1))
	done >> "$CORE_LOG_PATH"
	/etc/init.d/nikki clear_logs
	local size
	size=$(wc -c < "$CORE_LOG_PATH")
	check "trimmed to about half of the limit" "[ $size -le 5120 ] && [ $size -gt 4000 ]"
	check "the newest line is kept" "tail -n 1 \"\$CORE_LOG_PATH\" | grep -q 'line 399'"
	check "the first line is complete" "head -n 1 \"\$CORE_LOG_PATH\" | grep -q '^line '"

	section "life: the debug log changes nothing and leaks nothing"
	reset_config
	uci set nikki.@subscription[0].url='https://sub.example/path?token=DEBUGTOKEN42' 2> /dev/null
	uci commit nikki
	cp /etc/config/nikki "$WORK/debug-before.conf"
	/etc/nikki/scripts/debug.sh > "$WORK/debug.log" 2>&1
	check "the configuration is unchanged" "cmp -s /etc/config/nikki \"$WORK/debug-before.conf\""
	check "the API secret is hidden" "! grep -q -F \"\$(uci -q get nikki.mixin.api_secret)\" \"$WORK/debug.log\""
	check "the MCP token is hidden" "! grep -q -F '$TOKEN' \"$WORK/debug.log\""
	check "the proxy password is hidden" "! grep -q -F \"\$(uci -q get nikki.@authentication[0].password)\" \"$WORK/debug.log\""
	reset_config
}

# subscription: downloads, their info, and what happens when they change

suite_subscription() {
	local pid m
	section "subscription: update"
	/etc/init.d/nikki stop > /dev/null 2>&1
	reset_config
	if [ ! -d /www/cgi-bin ] || ! pidof uhttpd > /dev/null; then
		bad "uhttpd serves the subscription (it is not running)"
		return
	fi
	cp "$FIXTURES/subscription.cgi" /www/cgi-bin/nikki-test-subscription
	chmod 755 /www/cgi-bin/nikki-test-subscription
	cp "$FIXTURES/profile.yaml" "$WORK/subscription.yaml"
	rm -f /etc/nikki/subscriptions/nikkitest.yaml
	uci -q batch > /dev/null <<- 'EOF'
		set nikki.nikkitest=subscription
		set nikki.nikkitest.name='nikkitest'
		set nikki.nikkitest.url='http://127.0.0.1/cgi-bin/nikki-test-subscription?token=SECRET123'
		set nikki.nikkitest.user_agent='clash.meta'
		set nikki.nikkitest.prefer='remote'
		set nikki.nikkitest.avaliable='an old value'
		add nikki subscription_header
		set nikki.@subscription_header[-1].subscription='nikkitest'
		set nikki.@subscription_header[-1].name='Authorization'
		set nikki.@subscription_header[-1].value='Bearer nikki-test-header'
		set nikki.@subscription_header[-1].for_info='1'
		set nikki.@subscription_header[-1].for_content='1'
		commit nikki
	EOF
	: > "$APP_LOG_PATH"
	local file=/etc/nikki/subscriptions/nikkitest.yaml
	/etc/init.d/nikki update_subscription nikkitest
	check "downloaded" "cmp -s $file \"$WORK/subscription.yaml\""
	check "success" "[ \"\$(uci -q get nikki.nikkitest.success)\" = 1 ]"
	check "used" "[ \"\$(uci -q get nikki.nikkitest.used)\" = '3 KB' ]"
	check "total" "[ \"\$(uci -q get nikki.nikkitest.total)\" = '10 GB' ]"
	check "available, with the old misspelled option removed" "[ \"\$(uci -q get nikki.nikkitest.available)\" = '10 GB' ] && [ -z \"\$(uci -q get nikki.nikkitest.avaliable)\" ]"
	check "expire and update time" "[ -n \"\$(uci -q get nikki.nikkitest.expire)\" ] && [ -n \"\$(uci -q get nikki.nikkitest.update)\" ]"
	check "nothing left uncommitted" "[ -z \"\$(uci changes nikki)\" ]"
	check "only readable by root" "ls -l $file | grep -q '^-rw-------'"
	check "no temporary files" "[ -z \"\$(ls \"\$TEMP_DIR\" | grep nikkitest)\" ]"
	check "the token of the URL is not logged" "! grep -q SECRET123 \"\$APP_LOG_PATH\""
	m=$(mtime $file)
	sleep 1
	/etc/init.d/nikki update_subscription nikkitest
	check "an unchanged subscription is not written again" "[ \$(mtime $file) = $m ]"

	section "subscription: failures keep the file"
	uci set nikki.nikkitest.url='http://127.0.0.1/cgi-bin/nikki-test-subscription?token=SECRET123&bad=1'
	uci commit nikki
	/etc/init.d/nikki update_subscription nikkitest
	check "an invalid profile is a failure" "[ \"\$(uci -q get nikki.nikkitest.success)\" = 0 ] && log_has 'Subscription is not valid.'"
	check "the file is kept" "cmp -s $file \"$WORK/subscription.yaml\""
	uci set nikki.nikkitest.url='http://127.0.0.1/cgi-bin/nikki-test-subscription?token=WRONG'
	uci commit nikki
	/etc/init.d/nikki update_subscription nikkitest
	check "a refused download is a failure" "log_has 'Subscription download failed.'"
	uci set nikki.nikkitest.url='http://127.0.0.1/cgi-bin/nikki-test-subscription?token=SECRET123'
	uci commit nikki

	section "subscription: scheduled updates reload only when the one in use changed"
	uci set nikki.config.profile='subscription:nikkitest'
	uci commit nikki
	/etc/init.d/nikki start
	wait_core
	check "the core runs with the subscription" "core_running && grep -q ss1 \"\$RUN_PROFILE_PATH\""
	pid=$(core_pid)
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki update_subscriptions reload
	check "no reload when it did not change" "! log_has 'The subscription in use changed, reload.'"
	check "the core is kept" "[ \"\$(core_pid)\" = \"$pid\" ]"
	sed -i 's/name: ss2,/name: ss2changed,/; s/ss1, ss2, DIRECT/ss1, ss2changed, DIRECT/; s/proxies: \[ss1, ss2\]/proxies: [ss1, ss2changed]/' "$WORK/subscription.yaml"
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki update_subscriptions reload
	sleep 2
	check "reload when it changed" "log_has 'The subscription in use changed, reload.'"
	check "downloaded once" "[ \$(grep -c 'Update subscription: nikkitest' \"\$APP_LOG_PATH\") = 1 ]"
	check "the profile in use has the change" "grep -q ss2changed \"\$RUN_PROFILE_PATH\""
	check "the core runs" "core_running"

	section "subscription: check_profile and prefer=local"
	/etc/init.d/nikki stop
	rm -f $file
	/etc/init.d/nikki check_profile > /dev/null 2>&1
	check "check_profile without the file exits with 2" "[ $? = 2 ]"
	uci set nikki.nikkitest.prefer='local'
	uci commit nikki
	/etc/init.d/nikki update_subscription nikkitest
	: > "$APP_LOG_PATH"
	/etc/init.d/nikki start
	wait_core
	check "a start with prefer=local does not download" "! log_has 'Download subscription.'"
	/etc/init.d/nikki stop
	rm -f /www/cgi-bin/nikki-test-subscription $file
	reset_config
}

# luci: the RPC methods of luci-app-nikki and their access control

# luci_call <method> [arguments]
luci_call() {
	ubus call luci.nikki "$1" "${2:-{\}}" 2> /dev/null
}

# subscription_field <field>: what subscription_status reports about the test subscription
subscription_field() {
	luci_call subscription_status | jsonfilter -q -e "@.subscriptions.nikkitest.$1"
}

# Users of LuCI with read or write access to luci-app-nikki only.
add_users() {
	local hash
	hash=$(uhttpd -m nikki-test-password)
	uci -q batch > /dev/null <<- EOF
		add rpcd login
		set rpcd.@login[-1].username='nikkitest_read'
		set rpcd.@login[-1].password='$hash'
		add_list rpcd.@login[-1].read='luci-app-nikki'
		add rpcd login
		set rpcd.@login[-1].username='nikkitest_write'
		set rpcd.@login[-1].password='$hash'
		add_list rpcd.@login[-1].read='luci-app-nikki'
		add_list rpcd.@login[-1].write='luci-app-nikki'
		commit rpcd
	EOF
}

remove_users() {
	local i
	for i in 1 2; do
		uci -q show rpcd | grep -q "username='nikkitest_" || break
		uci -q delete "$(uci -q show rpcd | grep "username='nikkitest_" | head -n 1 | cut -d. -f1-2)"
	done
	uci -q commit rpcd
}

# allowed <user> <object> <method>: whether a session of the user may call the method
allowed() {
	local session access
	session=$(ubus call session login "{\"username\": \"$1\", \"password\": \"nikki-test-password\"}" 2> /dev/null | jsonfilter -q -e '@.ubus_rpc_session')
	[ -n "$session" ] || return 1
	access=$(ubus call session access "{\"ubus_rpc_session\": \"$session\", \"scope\": \"ubus\", \"object\": \"$2\", \"function\": \"$3\"}" | jsonfilter -q -e '@.access')
	ubus call session destroy "{\"ubus_rpc_session\": \"$session\"}" > /dev/null 2>&1
	[ "$access" = true ]
}

suite_luci() {
	local result
	section "luci: access control"
	if ! ubus list luci.nikki > /dev/null 2>&1; then
		bad "the RPC object luci.nikki exists (luci-app-nikki is not installed)"
		return
	fi
	/etc/init.d/nikki stop > /dev/null 2>&1
	reset_config
	add_users
	check "read access can read the status" "allowed nikkitest_read luci.nikki subscription_status && allowed nikkitest_read luci.nikki log_tail"
	check "read access cannot save files" "! allowed nikkitest_read luci.nikki save_file"
	check "read access cannot call the API of the core" "! allowed nikkitest_read luci.nikki api"
	check "read access cannot see the API secret" "! allowed nikkitest_read luci.nikki profile"
	check "read access cannot control services" "! allowed nikkitest_read rc init"
	check "write access can save files and control the service" "allowed nikkitest_write luci.nikki save_file && allowed nikkitest_write rc init"
	remove_users

	section "luci: what the pages read"
	/etc/init.d/nikki start
	wait_core
	result=$(luci_call version)
	check "versions" "[ -n \"\$(jr '@.core')\" ]"
	result=$(luci_call profile '{"defaults": {"secret": null, "external-controller": null, "external-ui-name": "x", "proxies": "y"}}')
	check "the API settings of the profile in use" "[ \"\$(jr '@.secret')\" = \"\$(uci -q get nikki.mixin.api_secret)\" ] && [ \"\$(jr '@[\"external-controller\"]')\" = \"\$(uci -q get nikki.mixin.api_listen)\" ]"
	check "nothing else of the profile" "[ \"\$(jr '@.proxies')\" = y ]"
	result=$(luci_call proxy_groups)
	check "the proxy groups" "[ \"\$(jr '@.groups[0]')\" = Proxy ]"
	result=$(luci_call api '{"method": "GET", "path": "/version"}')
	check "the API of the core" "[ -n \"\$(jr '@.version')\" ]"
	result=$(luci_call api '{"method": "GET", "path": "version"}')
	check "the API only takes paths" "[ -z \"\$(jr '@.version')\" ]"

	section "luci: logs are read in parts"
	printf 'one\ntwo\n' > "$APP_LOG_PATH"
	result=$(luci_call log_tail '{"name": "app", "offset": 0, "marker": ""}')
	local offset marker
	offset=$(jr '@.offset')
	marker=$(jr '@.marker')
	check "the whole log at first" "[ \"\$(jr '@.data')\" = \"\$(printf 'one\ntwo\n')\" ] && [ \"$offset\" = 8 ]"
	printf 'three\nfour' >> "$APP_LOG_PATH"
	result=$(luci_call log_tail "{\"name\": \"app\", \"offset\": $offset, \"marker\": \"$marker\"}")
	check "then what was added, in whole lines" "[ \"\$(jr '@.data')\" = three ] && [ \"\$(jr '@.reset')\" = false ] && [ \"\$(jr '@.offset')\" = 14 ]"
	: > "$APP_LOG_PATH"
	printf 'new\n' >> "$APP_LOG_PATH"
	result=$(luci_call log_tail "{\"name\": \"app\", \"offset\": $offset, \"marker\": \"$marker\"}")
	check "a cleared log is read again" "[ \"\$(jr '@.reset')\" = true ] && [ \"\$(jr '@.data')\" = new ]"
	result=$(luci_call log_tail '{"name": "../../etc/shadow", "offset": 0, "marker": ""}')
	check "only the logs of nikki" "[ -n \"\$(jr '@.error')\" ]"

	section "luci: files are saved whole and checked"
	local profile=/etc/nikki/profiles/nikki-test-save.yaml
	printf 'proxies: []\n' > $profile
	chmod 600 $profile
	result=$(luci_call save_file "{\"path\": \"$profile\", \"data\": \"proxies:\\n\", \"append\": false, \"commit\": false}")
	check "a part is accepted" "[ \"\$(jr '@.success')\" = true ]"
	check "the file is not changed before the last part" "[ \"\$(cat $profile)\" = 'proxies: []' ]"
	result=$(luci_call save_file "{\"path\": \"$profile\", \"data\": \"  - {name: a, type: direct}\\n\", \"append\": true, \"commit\": true}")
	check "the last part replaces the file" "[ \"\$(jr '@.success')\" = true ] && yaml_is $profile '.proxies[0].name' a"
	check "the mode of the file is kept" "ls -l $profile | grep -q '^-rw-------'"
	result=$(luci_call save_file "{\"path\": \"$profile\", \"data\": \"proxies: [\\n\", \"append\": false, \"commit\": true}")
	check "invalid YAML is refused" "[ \"\$(jr '@.success')\" = false ] && [ -n \"\$(jr '@.error')\" ]"
	check "and the file is kept" "yaml_is $profile '.proxies[0].name' a && [ -z \"\$(ls -a /etc/nikki/profiles | grep luci-tmp)\" ]"
	result=$(luci_call save_file '{"path": "/etc/nikki/mixin.yaml", "data": "", "append": false, "commit": true}')
	check "an empty mixin file is fine" "[ \"\$(jr '@.success')\" = true ] && [ ! -s /etc/nikki/mixin.yaml ]"
	for path in /etc/nikki/run/config.yaml /etc/config/nikki /etc/nikki/profiles/../../config/nikki /etc/nikki/profiles/x.sh; do
		result=$(luci_call save_file "{\"path\": \"$path\", \"data\": \"x: 1\\n\", \"append\": false, \"commit\": true}")
		check "$path cannot be saved" "[ \"\$(jr '@.success')\" = false ]"
	done
	rm -f $profile
	reset_config
	/etc/init.d/nikki stop

	section "luci: subscriptions are updated in the background"
	if [ ! -d /www/cgi-bin ] || ! pidof uhttpd > /dev/null; then
		bad "uhttpd serves the subscription (it is not running)"
		return
	fi
	cp "$FIXTURES/subscription.cgi" /www/cgi-bin/nikki-test-subscription
	chmod 755 /www/cgi-bin/nikki-test-subscription
	cp "$FIXTURES/profile.yaml" "$WORK/subscription.yaml"
	uci -q batch > /dev/null <<- 'EOF'
		set nikki.nikkitest=subscription
		set nikki.nikkitest.name='nikkitest'
		set nikki.nikkitest.url='http://127.0.0.1/cgi-bin/nikki-test-subscription?token=SECRET123'
		set nikki.nikkitest.user_agent='clash.meta'
		add nikki subscription_header
		set nikki.@subscription_header[-1].subscription='nikkitest'
		set nikki.@subscription_header[-1].name='Authorization'
		set nikki.@subscription_header[-1].value='Bearer nikki-test-header'
		commit nikki
	EOF
	result=$(luci_call update_subscription '{"section_id": "nikkitest"}')
	check "the update starts" "[ \"\$(jr '@.success')\" = true ]"
	wait_for 30 "[ \"\$(subscription_field success)\" = 1 ] && [ \"\$(subscription_field updating)\" = false ]"
	check "and ends with the info of the subscription" "[ \"\$(subscription_field success)\" = 1 ] && [ \"\$(subscription_field total)\" = '10 GB' ]"
	result=$(luci_call update_subscription '{"section_id": "nikkitest; reboot"}')
	check "only subscriptions can be updated" "[ \"\$(jr '@.success')\" = false ]"
	local updated
	updated=$(subscription_field update)
	sleep 1
	result=$(luci_call update_subscriptions)
	check "all of them as well" "[ \"\$(jr '@.success')\" = true ]"
	wait_for 30 "[ \"\$(subscription_field update)\" != '$updated' ] && [ \"\$(subscription_field updating)\" = false ]"
	check "the status shows the new update" "[ \"\$(subscription_field update)\" != '$updated' ]"
	wait_for 10 "! pgrep -f 'nikki update_subscription' > /dev/null"
	check "no update is left running" "! pgrep -f 'nikki update_subscription' > /dev/null"
	rm -f /www/cgi-bin/nikki-test-subscription /etc/nikki/subscriptions/nikkitest.yaml
	reset_config
}

# mcp: the MCP server over stdio and HTTP

INITIALIZE='{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"nikki-test","version":"1"}}}'
INITIALIZED='{"jsonrpc":"2.0","method":"notifications/initialized"}'

# mcp_call <tool> <arguments> [option of nikki-mcp]: the answer to the call
mcp_call() {
	printf '%s\n%s\n{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"%s","arguments":%s}}\n' \
		"$INITIALIZE" "$INITIALIZED" "$1" "$2" | /usr/bin/nikki-mcp $3 | sed -n 2p
}

# mcp_tools [option of nikki-mcp]: the names of the tools
mcp_tools() {
	printf '%s\n%s\n{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n' "$INITIALIZE" "$INITIALIZED" \
		| /usr/bin/nikki-mcp $1 | sed -n 2p | jsonfilter -e '@.result.tools[*].name'
}

# whether the tool call in $result failed
failed_call() {
	[ "$(jr '@.result.isError')" = true ]
}

# http_status <token> <data> [curl options]: the status of a POST to the endpoint
http_status() {
	local token="$1" data="$2"
	shift 2
	curl -s -o "$WORK/http.out" -w '%{http_code}' -H "Authorization: Bearer $token" \
		-H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
		"$@" --data-binary "$data" http://127.0.0.1/cgi-bin/nikki-mcp
}

suite_mcp() {
	local result
	section "mcp: stdio"
	/etc/init.d/nikki stop > /dev/null 2>&1
	reset_config
	result=$(printf '%s\n' "$INITIALIZE" | /usr/bin/nikki-mcp)
	check "initialize" "[ \"\$(jr '@.result.serverInfo.name')\" = nikki ]"
	check "the tools" "mcp_tools | grep -q -x set_options && mcp_tools | grep -q -x mihomo_api"
	check "read-only has no tools that change anything" "! mcp_tools --read-only | grep -q -x set_options && mcp_tools --read-only | grep -q -x get_config"
	result=$(mcp_call get_config '{"types": ["proxy"]}')
	check "get_config" "! failed_call && jr '@.result.content[0].text' | grep -q tcp_mode"
	/etc/init.d/nikki start
	wait_core
	result=$(mcp_call get_status '{}')
	check "get_status" "! failed_call"
	result=$(mcp_call mihomo_api '{"method": "GET", "path": "/configs"}')
	check "the API of the core" "! failed_call"
	result=$(mcp_call mihomo_api '{"method": "PUT", "path": "/configs", "body": {"path": "/tmp/x.yaml"}}')
	check "replacing the configuration of the core is refused" "failed_call"
	result=$(mcp_call mihomo_api '{"method": "PATCH", "path": "/configs", "body": {"tun": {"enable": false}}}')
	check "changing the TUN of the core is refused" "failed_call"
	result=$(mcp_call mihomo_api '{"method": "PATCH", "path": "/configs", "body": {"mode": "rule"}}')
	check "changing the mode is allowed" "! failed_call"

	section "mcp: unconfirmed changes are rolled back, also after a restart of the router"
	local before
	before=$(uci -q get nikki.config.scheduled_restart_cron)
	result=$(mcp_call set_options '{"section": "config", "options": {"scheduled_restart_cron": "0 5 * * *"}}')
	check "set_options" "! failed_call && [ \"\$(uci -q get nikki.config.scheduled_restart_cron)\" = '0 5 * * *' ]"
	result=$(mcp_call service_control '{"action": "reload"}')
	check "service_control" "! failed_call"
	check "the rollback is kept on the flash while the countdown runs" "[ -s /etc/nikki/.mcp-rollback/state.json ] && [ -s /etc/nikki/.mcp-rollback/config ]"
	# a restart of the router: the countdown and everything in RAM are gone
	pkill -f -- '--rollback ' 2> /dev/null
	rm -rf /var/run/nikki-mcp
	: > "$APP_LOG_PATH"
	/usr/bin/nikki-mcp --boot-rollback
	check "the change is rolled back at boot" "[ \"\$(uci -q get nikki.config.scheduled_restart_cron)\" = '$before' ]"
	check "the rollback is logged" "log_has 'not confirmed before the router restarted'"
	check "the copy on the flash is removed" "[ ! -e /etc/nikki/.mcp-rollback ]"
	result=$(mcp_call set_options '{"section": "config", "options": {"scheduled_restart_cron": "0 6 * * *"}}')
	result=$(mcp_call service_control '{"action": "reload"}')
	result=$(mcp_call confirm_changes '{}')
	check "confirmed changes are kept" "! failed_call && [ \"\$(uci -q get nikki.config.scheduled_restart_cron)\" = '0 6 * * *' ]"
	check "and not kept on the flash" "[ ! -e /etc/nikki/.mcp-rollback ]"
	# a restart that keeps /tmp, as in a container: the journal in RAM is still there, its watchdog is not
	result=$(mcp_call set_options '{"section": "config", "options": {"scheduled_restart_cron": "0 7 * * *"}}')
	result=$(mcp_call service_control '{"action": "reload"}')
	pkill -f -- '--rollback ' 2> /dev/null
	/usr/bin/nikki-mcp --boot-rollback
	check "a restart that keeps /tmp: rolled back at boot" "[ \"\$(uci -q get nikki.config.scheduled_restart_cron)\" = '0 6 * * *' ]"
	check "and the journal in RAM is removed with it" "[ ! -e /var/run/nikki-mcp/journal ]"
	result=$(mcp_call set_options '{"section": "config", "options": {"scheduled_restart_cron": "0 8 * * *"}}')
	check "the next change works without a warning about the old one" "! failed_call && ! jr '@.result.content[*].text' | grep -q 'can no longer be reverted'" "echo \"\$result\""
	check "and the rollback at boot stays the last one" "grep -q 'before the router restarted' /var/run/nikki-mcp/last_rollback.json"
	result=$(mcp_call revert_changes '{}')
	reset_config

	section "mcp: HTTP"
	if ! pidof uhttpd > /dev/null || [ ! -e /www/cgi-bin/nikki-mcp ]; then
		bad "uhttpd serves the endpoint (it is not running)"
		return
	fi
	check "initialize" "[ \"\$(http_status \"\$TOKEN\" \"\$INITIALIZE\")\" = 200 ] && grep -q serverInfo \"\$WORK/http.out\""
	check "a wrong token is refused" "[ \"\$(http_status wrong-token-0123456789 \"\$INITIALIZE\")\" = 401 ]"
	check "other sites are refused" "[ \"\$(http_status \"\$TOKEN\" \"\$INITIALIZE\" -H 'Origin: http://evil.example')\" = 403 ]"
	head -c 9437184 /dev/zero > "$WORK/large.json"
	check "a body that is too large is refused" "[ \"\$(http_status \"\$TOKEN\" \"@\$WORK/large.json\")\" = 413 ]"
	rm -f "$WORK/large.json"
	uci set nikki.mcp.enabled=0
	uci commit nikki
	check "nothing is served when it is disabled" "[ \"\$(http_status \"\$TOKEN\" \"\$INITIALIZE\")\" = 403 ]"
	reset_config
	/etc/init.d/nikki stop
}

setup
for suite in $SUITES; do
	"suite_$suite"
done
teardown

echo
echo "RESULT: $PASS passed, $FAIL failed"
if [ "$FAIL" -gt 0 ]; then
	echo "failed:$FAILED"
	exit 1
fi
