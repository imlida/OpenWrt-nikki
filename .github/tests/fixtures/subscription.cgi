#!/bin/sh
# A subscription server for the tests: the token in the query, the header and the user agent
# have to be right. The content is /tmp/nikki-test/subscription.yaml.
if [ "$HTTP_AUTHORIZATION" != "Bearer nikki-test-header" ] || [ "$HTTP_USER_AGENT" != "clash.meta" ]; then
	printf 'Status: 403 Forbidden\r\nContent-Type: text/plain\r\n\r\nforbidden\n'
	exit 0
fi
case "$QUERY_STRING" in
	*token=SECRET123*) ;;
	*) printf 'Status: 404 Not Found\r\n\r\n'; exit 0 ;;
esac
printf 'Content-Type: text/yaml\r\n'
printf 'Subscription-Userinfo: upload=1024; download=2048; total=10737418240; expire=1893456000\r\n\r\n'
case "$QUERY_STRING" in
	*bad=1*) echo "hello: world" ;;
	*) cat /tmp/nikki-test/subscription.yaml ;;
esac
