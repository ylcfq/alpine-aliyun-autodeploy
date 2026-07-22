#!/bin/sh

# Read-only BBR/FQ readiness and current-state checks for Alpine.

set -u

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

info() {
	printf '%s\n' "[INFO] $*"
}

read_value() {
	file=$1
	if [ -r "$file" ]; then
		cat "$file"
	else
		printf '%s\n' ''
	fi
}

has_setting() {
	pattern=$1
	if [ -f /etc/sysctl.conf ] && grep -Eq "$pattern" /etc/sysctl.conf; then
		return 0
	fi
	for config_file in /etc/sysctl.d/*.conf; do
		[ -f "$config_file" ] || continue
		grep -Eq "$pattern" "$config_file" && return 0
	done
	return 1
}

printf '%s\n' 'Alpine BBR/FQ check (read-only)'
printf '%s\n' '================================'

[ "$(id -u)" -eq 0 ] && pass 'running as root' || warn 'not running as root; read-only checks may be incomplete'
kernel_release=$(uname -r 2>/dev/null || printf '%s' unknown)
info "kernel: $kernel_release"

bbr_module_path=''
if command -v find >/dev/null 2>&1; then
	bbr_module_path=$(find "/lib/modules/$kernel_release" -type f \( \
		-name 'tcp_bbr.ko' -o \
		-name 'tcp_bbr.ko.gz' -o \
		-name 'tcp_bbr.ko.xz' -o \
		-name 'tcp_bbr.ko.zst' \
	\) -print 2>/dev/null | head -n 1)
	if [ -n "$bbr_module_path" ]; then
		pass "BBR kernel module file exists: $bbr_module_path"
	else
		info "no tcp_bbr module file was found for kernel $kernel_release"
	fi
else
	warn 'find is not installed; BBR module file could not be inspected'
fi

available_cc=$(read_value /proc/sys/net/ipv4/tcp_available_congestion_control)
current_cc=$(read_value /proc/sys/net/ipv4/tcp_congestion_control)
if printf '%s\n' " $available_cc " | grep -Eq '[[:space:]]bbr[[:space:]]'; then
	pass "BBR is supported by the running kernel (available: $available_cc)"
elif [ -n "$bbr_module_path" ]; then
	warn "BBR module exists but is not loaded (available: ${available_cc:-unknown})"
else
	fail "BBR is not listed by the running kernel (available: ${available_cc:-unknown})"
fi

if [ "$current_cc" = bbr ]; then
	pass 'current TCP congestion control is bbr'
else
	warn "current TCP congestion control is ${current_cc:-unknown}, not bbr"
fi

default_qdisc=$(read_value /proc/sys/net/core/default_qdisc)
case "$default_qdisc" in
	fq)
		pass 'default network qdisc is fq'
		;;
	'')
		warn 'net.core.default_qdisc is unavailable on this kernel'
		;;
	*)
		warn "default network qdisc is ${default_qdisc}, not fq"
		;;
esac

if [ -d /sys/module/tcp_bbr ] || grep -Eq '(^|[[:space:]])tcp_bbr([[:space:]]|$)' /proc/modules 2>/dev/null; then
	pass 'tcp_bbr module is loaded or built into the kernel'
elif [ -n "$bbr_module_path" ]; then
	info 'tcp_bbr module is available on disk but is not loaded; modprobe tcp_bbr can load it'
else
	info 'tcp_bbr is not currently shown as a loaded module'
fi

if command -v tc >/dev/null 2>&1; then
	qdisc_output=$(tc qdisc show 2>/dev/null || printf '%s\n' '')
	if printf '%s\n' "$qdisc_output" | grep -Eq '^qdisc fq([[:space:]]|$)'; then
		pass 'at least one interface currently uses fq'
	else
		warn 'tc is available, but no interface currently reports fq'
	fi
	printf '%s\n' "$qdisc_output" | sed -n '/^qdisc /p' | while IFS= read -r line; do
		info "$line"
	done
else
	warn 'tc is not installed; active interface qdiscs could not be inspected'
fi

if has_setting '^[[:space:]]*net\.ipv4\.tcp_congestion_control[[:space:]]*=[[:space:]]*bbr([[:space:]]|$)'; then
	pass 'persistent BBR sysctl setting is present'
else
	warn 'persistent BBR sysctl setting was not found'
fi
if has_setting '^[[:space:]]*net\.core\.default_qdisc[[:space:]]=[[:space:]]*fq([[:space:]]|$)'; then
	pass 'persistent fq sysctl setting is present'
else
	warn 'persistent fq sysctl setting was not found'
fi

printf '%s\n' '--------------------------------'
printf '%s\n' "Passed: $PASS_COUNT  Failed: $FAIL_COUNT  Warnings: $WARN_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
