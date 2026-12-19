#!/bin/sh

# Nikki's installer

# check env
if [[ ! -x "/bin/opkg" && ! -x "/usr/bin/apk" || ! -x "/sbin/fw4" ]]; then
	echo "only supports OpenWrt build with firewall4!"
	exit 1
fi

# include openwrt_release
. /etc/openwrt_release

# get branch/arch
arch="$DISTRIB_ARCH"
branch=
case "$DISTRIB_RELEASE" in
	*"24.10"*)
		branch="openwrt-24.10"
		;;
	*"25.12"*)
		branch="openwrt-25.12"
		;;
	"SNAPSHOT")
		branch="SNAPSHOT"
		;;
	*)
		echo "unsupported release: $DISTRIB_RELEASE"
		exit 1
		;;
esac

# feed url
repository_url="https://nikkinikki.pages.dev"
feed_url="$repository_url/$branch/$arch/nikki"

# downloads and keys, removed at the end
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

fail() {
	echo "$1"
	exit 1
}

# the file name and checksum of a package in the index of the feed
package_entry() {
	awk -v package="$1" '
		/^Package: / { found = ($2 == package) }
		found && /^Filename: / { filename = $2 }
		found && /^SHA256sum: / { sha256 = $2 }
		END { if (filename != "" && sha256 != "") print filename, sha256 }
	' "$work_dir/Packages"
}

if [ -x "/bin/opkg" ]; then
	# update feeds
	echo "update feeds"
	opkg update
	# get languages
	echo "get languages"
	languages=$(opkg list-installed luci-i18n-base-* | cut -d ' ' -f 1 | cut -d '-' -f 4-)
	# get the index of the feed, which is signed with the key of the feed
	echo "get index"
	wget -O "$work_dir/key-build.pub" "$repository_url/key-build.pub" || fail "failed to get the key of the feed"
	wget -O "$work_dir/Packages" "$feed_url/Packages" || fail "failed to get the index of the feed"
	wget -O "$work_dir/Packages.sig" "$feed_url/Packages.sig" || fail "failed to get the signature of the index"
	usign -V -q -m "$work_dir/Packages" -p "$work_dir/key-build.pub" || fail "the index of the feed has no valid signature"
	# download ipks, which have to match the index
	echo "download ipks"
	packages="mihomo-meta nikki luci-app-nikki"
	for lang in $languages; do
		packages="$packages luci-i18n-nikki-$lang"
	done
	files=
	for package in $packages; do
		entry=$(package_entry "$package")
		if [ -z "$entry" ]; then
			# not every language has a translation
			echo "$package is not in the feed"
			continue
		fi
		file="${entry% *}"
		sha256="${entry#* }"
		wget -O "$work_dir/$file" "$feed_url/$file" || fail "failed to download $file"
		[ "$(sha256sum "$work_dir/$file" | cut -d ' ' -f 1)" = "$sha256" ] || fail "$file does not match the index of the feed"
		files="$files $work_dir/$file"
	done
	case " $files " in
		*/nikki_*) ;;
		*) fail "nikki is not in the feed" ;;
	esac
	# install ipks
	echo "install ipks"
	opkg install $files || fail "failed to install ipks"
elif [ -x "/usr/bin/apk" ]; then
	# update feeds
	echo "update feeds"
	apk update
	# get languages
	echo "get languages"
	languages=$(apk list --installed --manifest luci-i18n-base-* | cut -d ' ' -f 1 | cut -d '-' -f 4-)
	# trust the key of the feed for this installation only
	echo "get key"
	mkdir "$work_dir/keys"
	cp /etc/apk/keys/* "$work_dir/keys/"
	wget -O "$work_dir/keys/nikki.pem" "$repository_url/public-key.pem" || fail "failed to get the key of the feed"
	# install apks from remote repository
	echo "install apks from remote repository"
	apk add --keys-dir "$work_dir/keys" -X "$feed_url/packages.adb" mihomo-meta nikki luci-app-nikki || fail "failed to install apks"
	for lang in $languages; do
		apk add --keys-dir "$work_dir/keys" -X "$feed_url/packages.adb" "luci-i18n-nikki-$lang"
	done
fi

echo "success"
