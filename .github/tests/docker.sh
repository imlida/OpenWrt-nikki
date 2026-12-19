#!/bin/sh
# Run the tests in a new OpenWrt container, with a WAN and a LAN network. The packages are
# installed from the feed of nikki for their dependencies and the core, then openwrt.sh copies
# the files of this repository over them. The container and its networks are removed afterwards.
#
# usage: docker.sh <image> [suite...]
#   e.g. docker.sh openwrt/rootfs:x86-64-24.10.8
# The host needs the kernel modules of the rules that are tested, see test.yml.

IMAGE=${1:?usage: docker.sh <image> [suite...]}
shift
REPO=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
NAME=nikki-test-$$

cleanup() {
	docker rm -f "$NAME" > /dev/null 2>&1
	docker network rm "$NAME-wan" "$NAME-lan" > /dev/null 2>&1
}
trap cleanup EXIT

fail() {
	echo "::error::$*"
	exit 1
}

run() {
	docker exec -w /tmp "$NAME" "$@"
}

# What the router logged, for a failure.
dump() {
	echo "::group::system log"
	run logread | tail -n 200
	echo "::endgroup::"
}

echo "::group::start $IMAGE"
docker network create "$NAME-wan" > /dev/null || fail "cannot create the WAN network"
# without a gateway, so that the default route goes through the WAN
docker network create --internal "$NAME-lan" > /dev/null || fail "cannot create the LAN network"
docker create --name "$NAME" --network "$NAME-wan" \
	--cap-add NET_ADMIN --cap-add NET_RAW --device /dev/net/tun \
	-v "$REPO:/repo:ro" --entrypoint /bin/sh "$IMAGE" /repo/.github/tests/boot.sh > /dev/null \
	|| fail "cannot create the container"
# connected before the start, netifd owns the default route afterwards
docker network connect "$NAME-lan" "$NAME" || fail "cannot connect the LAN network"
docker start "$NAME" > /dev/null || fail "cannot start the container"
up=
for _ in $(seq 60); do
	if run ubus call network.interface.wan status 2> /dev/null | grep -q '"up": true'; then
		up=1
		break
	fi
	sleep 1
done
if [ -z "$up" ]; then
	dump
	fail "the WAN does not come up"
fi
run sh -c '. /etc/openwrt_release; echo "$DISTRIB_DESCRIPTION $DISTRIB_ARCH"'
echo "::endgroup::"

echo "::group::install the packages"
if ! run sh /repo/feed.sh; then
	dump
	fail "cannot add the feed"
fi
if run test -x /usr/bin/apk; then
	run apk add mihomo-meta nikki luci-app-nikki uhttpd
else
	run opkg install mihomo-meta nikki luci-app-nikki uhttpd
fi || {
	dump
	fail "cannot install the packages"
}
echo "::endgroup::"

if ! run sh /repo/.github/tests/openwrt.sh /repo "$@"; then
	dump
	exit 1
fi
