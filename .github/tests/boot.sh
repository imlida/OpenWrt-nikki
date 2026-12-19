#!/bin/sh
# Entry point of the OpenWrt container that docker.sh starts. Docker has given the interfaces
# their addresses already: the one with the default route is the WAN, the other one the LAN.
# The network configuration is written for them before /sbin/init takes over.

wan=$(ip -4 route show default | awk '{ print $5; exit }')
gateway=$(ip -4 route show default | awk '{ print $3; exit }')
lan=
for path in /sys/class/net/*; do
	device=${path##*/}
	if [ "$device" != lo ] && [ "$device" != "$wan" ]; then
		lan=$device
	fi
done

address() {
	ip -o -4 addr show dev "$1" | awk '{ print $4; exit }'
}

cat > /etc/config/network << EOF
config interface 'loopback'
	option device 'lo'
	option proto 'static'
	option ipaddr '127.0.0.1'
	option netmask '255.0.0.0'

config device
	option name 'br-lan'
	option type 'bridge'
	list ports '$lan'

config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	list ipaddr '$(address "$lan")'

config interface 'wan'
	option device '$wan'
	option proto 'static'
	list ipaddr '$(address "$wan")'
	option gateway '$gateway'
	list dns '1.1.1.1'
	list dns '8.8.8.8'
EOF

exec /sbin/init
