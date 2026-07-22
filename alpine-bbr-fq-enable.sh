#!/bin/sh

# Enable BBR and fq on Alpine, apply them now, and persist them across reboots.

set -eu

CONFIG_FILE="/etc/sysctl.d/99-bbr-fq.conf"

log() {
	printf '%s\n' "[alpine-bbr-fq] $*"
}

warn() {
	printf '%s\n' "[alpine-bbr-fq] WARN: $*" >&2
}

die() {
	printf '%s\n' "[alpine-bbr-fq] ERROR: $*" >&2
	exit 1
}

has_bbr() {
	available=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || printf '%s\n' '')
	printf '%s\n' " $available " | grep -Eq '[[:space:]]bbr[[:space:]]'
}

[ "$(id -u)" -eq 0 ] || die 'run this script as root'
[ -f /etc/alpine-release ] || die 'this script requires Alpine Linux'

kernel_release=$(uname -r)
module_path=$(find "/lib/modules/$kernel_release" -type f \( \
	-name 'tcp_bbr.ko' -o \
	-name 'tcp_bbr.ko.gz' -o \
	-name 'tcp_bbr.ko.xz' -o \
	-name 'tcp_bbr.ko.zst' \
\) -print 2>/dev/null | head -n 1)

if [ -n "$module_path" ]; then
	log "BBR module found: $module_path"
elif has_bbr; then
	log 'BBR is built into the running kernel'
else
	die "tcp_bbr is not available for kernel $kernel_release"
fi

if [ -n "$module_path" ]; then
	if ! command -v modprobe >/dev/null 2>&1; then
		log 'modprobe is missing; installing kmod'
		apk add --no-cache kmod
	fi
	log 'Loading tcp_bbr'
	modprobe tcp_bbr || die 'failed to load tcp_bbr'
fi

if ! has_bbr; then
	die 'BBR is still not listed after loading tcp_bbr'
fi

if ! command -v tc >/dev/null 2>&1; then
	log 'tc is missing; installing iproute2'
	apk add --no-cache iproute2
fi
command -v tc >/dev/null 2>&1 || die 'tc is unavailable after installing iproute2'
command -v sysctl >/dev/null 2>&1 || die 'sysctl is missing'

mkdir -p /etc/sysctl.d
cat > "$CONFIG_FILE" <<'SYSCTL_EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
SYSCTL_EOF
chmod 644 "$CONFIG_FILE"

touch /etc/modules
if ! grep -Eq '^[[:space:]]*tcp_bbr([[:space:]]|$)' /etc/modules; then
	printf '%s\n' tcp_bbr >> /etc/modules
fi
if command -v rc-update >/dev/null 2>&1; then
	rc-update add modules boot >/dev/null 2>&1 || true
fi

log 'Applying persistent sysctl settings now'
sysctl -p "$CONFIG_FILE" >/dev/null || die 'failed to apply BBR/FQ sysctl settings'

interface_list=$(ip -o link show 2>/dev/null | awk -F': ' '{ split($2, name, "@"); if (name[1] != "lo") print name[1] }')
if [ -z "$interface_list" ]; then
	warn 'no non-loopback interface was found for an immediate fq qdisc update'
else
	for interface in $interface_list; do
		if tc qdisc replace dev "$interface" root fq >/dev/null 2>&1; then
			log "Applied fq qdisc to $interface"
		else
			warn "could not apply fq qdisc to $interface"
		fi
	done
fi

current_cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control)
default_qdisc=$(cat /proc/sys/net/core/default_qdisc)
[ "$current_cc" = bbr ] || die "current congestion control is $current_cc, not bbr"
[ "$default_qdisc" = fq ] || die "default qdisc is $default_qdisc, not fq"

if tc qdisc show 2>/dev/null | grep -Eq '^qdisc fq([[:space:]]|$)'; then
	log 'BBR and fq are active and persistent'
else
	warn 'BBR is active, but no interface currently reports an fq qdisc; reboot and verify again'
fi

log "Configuration file: $CONFIG_FILE"
log 'No reboot was performed. Re-run alpine-bbr-fq-check.sh to verify the final state.'
