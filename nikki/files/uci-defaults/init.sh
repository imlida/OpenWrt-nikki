#!/bin/sh

. "$IPKG_INSTROOT/etc/nikki/scripts/include.sh"

# check nikki.config.init
init=$(uci -q get nikki.config.init); [ -z "$init" ] && return

# generate random strings for the api secret and the authentication password: 16 hex digits of a
# random UUID each, 60 random bits as its version digit is fixed, and different, so that knowing
# one does not give away the other
random_string() {
	tr -d '-' < /proc/sys/kernel/random/uuid | cut -c 1-16
}

# set nikki.mixin.api_secret
uci set nikki.mixin.api_secret="$(random_string)"

# set nikki.@authentication[0].password
uci set nikki.@authentication[0].password="$(random_string)"

# remove nikki.config.init
uci del nikki.config.init

# commit
uci commit nikki

# exit with 0
exit 0
