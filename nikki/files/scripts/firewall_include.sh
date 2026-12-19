#!/bin/sh

# fw4 creates its table again on every reload, without the rules that let the traffic of the
# TUN device through: they are added again while the transparent proxy is set up.

. "$IPKG_INSTROOT/lib/functions.sh"
. "$IPKG_INSTROOT/etc/nikki/scripts/include.sh"

if [ ! -f "$HIJACKED_FLAG_PATH" ]; then
	exit 0
fi

config_load nikki
config_get tcp_mode "proxy" "tcp_mode"
config_get udp_mode "proxy" "udp_mode"

if [ "$tcp_mode" = "tun" ] || [ "$udp_mode" = "tun" ]; then
	add_fw4_tun_rules "$(profile_fact tun_device)"
fi

exit 0
