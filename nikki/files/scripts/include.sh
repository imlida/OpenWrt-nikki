#!/bin/sh

# paths
HOME_DIR="/etc/nikki"
PROFILES_DIR="$HOME_DIR/profiles"
SUBSCRIPTIONS_DIR="$HOME_DIR/subscriptions"
MIXIN_FILE_PATH="$HOME_DIR/mixin.yaml"
RUN_DIR="$HOME_DIR/run"
RUN_PROFILE_PATH="$RUN_DIR/config.yaml"
PROVIDERS_DIR="$RUN_DIR/providers"
RULE_PROVIDERS_DIR="$PROVIDERS_DIR/rule"
PROXY_PROVIDERS_DIR="$PROVIDERS_DIR/proxy"

# log
LOG_DIR="/var/log/nikki"
APP_LOG_PATH="$LOG_DIR/app.log"
CORE_LOG_PATH="$LOG_DIR/core.log"

# temp
TEMP_DIR="/var/run/nikki"
PID_FILE_PATH="$TEMP_DIR/nikki.pid"
STARTED_FLAG_PATH="$TEMP_DIR/started.flag"
HIJACKED_FLAG_PATH="$TEMP_DIR/hijacked.flag"
BRIDGE_NF_CALL_IPTABLES_FLAG_PATH="$TEMP_DIR/bridge_nf_call_iptables.flag"
BRIDGE_NF_CALL_IP6TABLES_FLAG_PATH="$TEMP_DIR/bridge_nf_call_ip6tables.flag"
## the profile is generated in RAM, and only copied to RUN_PROFILE_PATH when it changed
BUILD_PROFILE_PATH="$TEMP_DIR/build.yaml"
BUILD_FACTS_PATH="$TEMP_DIR/build.facts.json"
## what the service needs to know about the profile in use: listeners, DNS, TUN device and API
FACTS_PATH="$TEMP_DIR/facts.json"
## a profile that passed check_profile: the next start does not test it again
TESTED_PROFILE_PATH="$TEMP_DIR/tested.yaml"
CHECK_PROFILE_PATH="$TEMP_DIR/check.yaml"
CHECK_FACTS_PATH="$TEMP_DIR/check.facts.json"
## the nftables rules of the transparent proxy, as they were applied
HIJACK_NFT_PATH="$TEMP_DIR/hijack.nft"
## subscriptions that are being updated in the background: <section>.pid
SUBSCRIPTION_STATE_DIR="$TEMP_DIR/subscription"

# ucode
UCODE_DIR="$HOME_DIR/ucode"
INCLUDE_UC="$UCODE_DIR/include.uc"
MIXIN_UC="$UCODE_DIR/mixin.uc"
GEODATA_UC="$UCODE_DIR/geodata.uc"
HIJACK_UT="$UCODE_DIR/hijack.ut"

# scripts
SH_DIR="$HOME_DIR/scripts"
INCLUDE_SH="$SH_DIR/include.sh"
FIREWALL_INCLUDE_SH="$SH_DIR/firewall_include.sh"
WATCHDOG_SH="$SH_DIR/watchdog.sh"

# nftables
NFT_DIR="$HOME_DIR/nftables"
GEOIP_CN_NFT="$NFT_DIR/geoip_cn.nft"
GEOIP6_CN_NFT="$NFT_DIR/geoip6_cn.nft"

# functions
format_filesize() {
	local b; b=1
	local kb; kb=$((b * 1024))
	local mb; mb=$((kb * 1024))
	local gb; gb=$((mb * 1024))
	local tb; tb=$((gb * 1024))
	local pb; pb=$((tb * 1024))
	local size; size="$1"
	if [ -n "$size" ]; then
		if [ "$size" -lt "$kb" ]; then
			echo "$(awk "BEGIN {print $size / $b}") B"
		elif [ "$size" -lt "$mb" ]; then
			echo "$(awk "BEGIN {print $size / $kb}") KB"
		elif [ "$size" -lt "$gb" ]; then
			echo "$(awk "BEGIN {print $size / $mb}") MB"
		elif [ "$size" -lt "$tb" ]; then
			echo "$(awk "BEGIN {print $size / $gb}") GB"
		elif [ "$size" -lt "$pb" ]; then
			echo "$(awk "BEGIN {print $size / $tb}") TB"
		else
			echo "$(awk "BEGIN {print $size / $pb}") PB"
		fi
	fi
}

prepare_files() {
	if [ ! -d "$LOG_DIR" ]; then
		mkdir -p "$LOG_DIR"
	fi
	if [ ! -f "$APP_LOG_PATH" ]; then
		touch "$APP_LOG_PATH"
	fi
	if [ ! -f "$CORE_LOG_PATH" ]; then
		touch "$CORE_LOG_PATH"
	fi
	if [ ! -d "$TEMP_DIR" ]; then
		mkdir -p "$TEMP_DIR"
	fi
	# it holds the generated profile and the API secret
	chmod 700 "$TEMP_DIR"
}

log() {
	echo "[$(date "+%Y-%m-%d %H:%M:%S")] [$1] $2" >> "$APP_LOG_PATH"
}

# Log every line of a file, e.g. the error output of a command.
log_file() {
	local tag="$1" file="$2" line
	[ -s "$file" ] || return 0
	while IFS= read -r line || [ -n "$line" ]; do
		[ -n "$line" ] && log "$tag" "$line"
	done < "$file"
}

# Whether procd runs the core right now.
core_running() {
	[ "$(ubus call service list '{"name":"nikki"}' 2> /dev/null | jsonfilter -q -e '@.nikki.instances.nikki.running')" = "true" ]
}

# Whether procd gave up restarting the core: it is not running and no restart is pending.
core_gone() {
	local state running respawn
	state=$(ubus call service list '{"name":"nikki"}' 2> /dev/null) || return 1
	running=$(jsonfilter -q -s "$state" -e '@.nikki.instances.nikki.running')
	respawn=$(jsonfilter -q -s "$state" -e '@.nikki.instances.nikki.respawn')
	[ "$running" != "true" ] && [ -z "$respawn" ]
}

# A value of the profile in use, see FACTS_PATH.
profile_fact() {
	[ -f "$FACTS_PATH" ] && jsonfilter -q -i "$FACTS_PATH" -e "@.$1"
}

# The rules of fw4 that let the traffic of the TUN device through.
add_fw4_tun_rules() {
	local tun_device="$1"
	[ -n "$tun_device" ] || return 0
	remove_fw4_rules
	nft insert rule inet fw4 input iifname "$tun_device" counter accept comment "nikki"
	nft insert rule inet fw4 forward oifname "$tun_device" counter accept comment "nikki"
	nft insert rule inet fw4 forward iifname "$tun_device" counter accept comment "nikki"
}

remove_fw4_rules() {
	local chain handles handle
	for chain in input forward; do
		# in one pass: with -a, jsonfilter loses objects that cross the boundary of what it reads at once
		handles=$(nft --json list chain inet fw4 "$chain" 2> /dev/null | jsonfilter -q -e "@.nftables[@.rule.comment='nikki'].rule.handle")
		for handle in $handles; do
			nft delete rule inet fw4 "$chain" handle "$handle"
		done
	done
}
