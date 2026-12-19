#!/bin/sh

# Called when the dashboard is opened: when the core has no dashboard, e.g. because it could not
# download one, the dashboard of the package takes its place.

. "$IPKG_INSTROOT/etc/nikki/scripts/include.sh"

link_dashboard "always"
