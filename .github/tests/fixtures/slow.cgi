#!/bin/sh
# A server that is slow, for the tests: the GeoIP database of the tests, with some 500 KB of
# nothing in the middle that take 12 seconds.
file=/www/nikki-test/geoip.metadb
printf 'Content-Type: application/octet-stream\r\n\r\n'
# the search tree, and the 16 bytes that end it
head -c 22 "$file"
i=0
while [ "$i" -lt 12 ]; do
	head -c 40960 /dev/zero
	sleep 1
	i=$((i + 1))
done
# the metadata
tail -c +23 "$file"
