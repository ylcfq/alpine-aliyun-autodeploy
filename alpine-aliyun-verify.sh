#!/bin/sh

# Read-only acceptance checks for an Alpine Aliyun deployment.

set -u

STATE_DIR="/var/lib/aliyun-alpine-deploy"
PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0

pass() {
	printf '%s\n' "[PASS] $*"
	PASS_COUNT=$((PASS_COUNT + 1))
}

fail() {
	printf '%s\n' "[FAIL] $*"
	FAIL_COUNT=$((FAIL_COUNT + 1))
}

warn() {
	printf '%s\n' "[WARN] $*"
	WARN_COUNT=$((WARN_COUNT + 1))
}

printf '%s\n' 'Alpine Aliyun deployment verification (read-only)'
printf '%s\n' '================================================='

[ "$(id -u)" -eq 0 ] && pass 'running as root' || fail 'run this verifier as root'

if [ -f /etc/alpine-release ]; then
	release=$(cat /etc/alpine-release)
	case "$release" in
		3.23.*) pass "Alpine release is $release" ;;
		*) fail "expected Alpine 3.23.x, found $release" ;;
	esac
else
	fail '/etc/alpine-release is missing'
fi

root_source=$(awk '$2 == "/" { print $1; exit }' /proc/mounts)
root_device=$(readlink -f "$root_source" 2>/dev/null || printf '%s\n' "$root_source")
case "$root_device" in
	/dev/vda[0-9]*|/dev/vdap[0-9]*) pass "root filesystem is $root_device" ;;
	*) fail "root filesystem is $root_device, expected a /dev/vda partition" ;;
esac

if [ -f "$STATE_DIR/status" ] && [ "$(cat "$STATE_DIR/status")" = complete ]; then
	pass 'post-boot status is complete'
else
	fail 'post-boot status is not complete'
fi
[ -f "$STATE_DIR/complete" ] && pass 'completion record exists' || fail 'completion record is missing'
[ ! -e /etc/local.d/aliyun-alpine-postboot.start ] \
	&& pass 'one-time post-boot task is disabled' \
	|| fail 'one-time post-boot task is still enabled'

if grep -Fxq 'nameserver 1.1.1.1' /etc/resolv.conf \
	&& grep -Fxq 'nameserver 8.8.8.8' /etc/resolv.conf; then
	pass 'DNS servers are 1.1.1.1 and 8.8.8.8'
else
	fail 'expected DNS servers are missing from /etc/resolv.conf'
fi
grep -Eq '^(search|domain)[[:space:]]' /etc/resolv.conf \
	&& fail 'DNS search/domain is not blank' \
	|| pass 'DNS domain/search is blank'
if [ -f /etc/udhcpc/udhcpc.conf ] && grep -Fxq 'RESOLV_CONF="no"' /etc/udhcpc/udhcpc.conf; then
	pass 'DHCP is prevented from overwriting DNS'
else
	fail 'udhcpc DNS persistence setting is missing'
fi

branch="v$(cut -d. -f1,2 /etc/alpine-release 2>/dev/null || printf '%s' unknown)"
if [ -f /etc/apk/repositories ] \
	&& grep -Fxq "http://mirrors.aliyun.com/alpine/$branch/main" /etc/apk/repositories \
	&& grep -Fxq "http://mirrors.aliyun.com/alpine/$branch/community" /etc/apk/repositories; then
	pass 'Aliyun main/community repositories are configured'
else
	fail 'Aliyun main/community repositories are not configured as expected'
fi
grep -Eq '(^|/)(edge|edge-testing|edge-community)(/|$)' /etc/apk/repositories \
	&& fail 'edge repository detected' \
	|| pass 'no edge repository is configured'

for package in curl vim; do
	apk info -e "$package" >/dev/null 2>&1 \
		&& pass "$package is installed" \
		|| fail "$package is not installed"
done

if rc-service sshd status >/dev/null 2>&1; then
	pass 'sshd service is running'
else
	fail 'sshd service is not running'
fi
if sshd -T 2>/dev/null | grep -Eq '^permitrootlogin yes$'; then
	pass 'PermitRootLogin is enabled'
else
	fail 'PermitRootLogin is not enabled'
fi
if sshd -T 2>/dev/null | grep -Eq '^passwordauthentication yes$'; then
	pass 'PasswordAuthentication is enabled'
else
	fail 'PasswordAuthentication is not enabled'
fi
if command -v netstat >/dev/null 2>&1 && netstat -lnt 2>/dev/null | grep -Eq '(^|:)22[[:space:]]'; then
	pass 'TCP port 22 is listening'
else
	warn 'could not verify TCP port 22 with netstat'
fi

ip route 2>/dev/null | grep -q '^default ' \
	&& pass 'default route exists' \
	|| fail 'default route is missing'
if command -v nslookup >/dev/null 2>&1 && nslookup mirrors.aliyun.com >/dev/null 2>&1; then
	pass 'DNS resolution works for mirrors.aliyun.com'
else
	fail 'DNS resolution failed for mirrors.aliyun.com'
fi

if rc-service ntpd status >/dev/null 2>&1; then
	pass 'ntpd service is running'
else
	warn 'ntpd service status could not be confirmed'
fi
df -P / | awk 'NR == 2 { print "[INFO] root filesystem: " $1 ", used " $5 ", free " $4 }'

printf '%s\n' '-------------------------------------------------'
printf '%s\n' "Passed: $PASS_COUNT  Failed: $FAIL_COUNT  Warnings: $WARN_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
