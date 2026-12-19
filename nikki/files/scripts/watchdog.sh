#!/bin/sh

# Runs next to the core while the transparent proxy is enabled. procd restarts a core that
# crashes, but gives up when it keeps crashing: then nothing listens on the ports the traffic
# is sent to, and the network is down. The watchdog removes the transparent proxy in that case.

. "$IPKG_INSTROOT/etc/nikki/scripts/include.sh"

while sleep 10; do
	[ -f "$HIJACKED_FLAG_PATH" ] || continue
	core_gone || continue
	/etc/init.d/nikki failsafe
done
