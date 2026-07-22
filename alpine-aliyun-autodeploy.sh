#!/bin/sh

# Two-stage Alpine 3.23 deployment for the NodeSeek Aliyun ECS workflow.
# Stage 1 runs from the Alpine virt ISO, installs to /dev/vda, and reboots.
# Stage 2 runs once from the installed disk and configures DNS/repositories.

set -eu

TARGET_DISK="/dev/vda"
DEPLOY_HOSTNAME="${DEPLOY_HOSTNAME:-sosel}"
DEPLOY_TIMEZONE="PRC"
EXPECTED_BRANCH="v3.23"
MIRROR_LIST_URL="https://mirrors.alpinelinux.org/mirrors.txt"
STATE_DIR="/var/lib/aliyun-alpine-deploy"

ANSWER_FILE=""
TARGET_ROOT=""
TARGET_MOUNTED=0

log() {
	printf '%s\n' "[aliyun-alpine] $*"
}

die() {
	printf '%s\n' "[aliyun-alpine] ERROR: $*" >&2
	exit 1
}

cleanup() {
	stty echo 2>/dev/null || true
	if [ "$TARGET_MOUNTED" -eq 1 ] && [ -n "$TARGET_ROOT" ]; then
		umount "$TARGET_ROOT" 2>/dev/null || true
	fi
	if [ -n "$ANSWER_FILE" ]; then
		rm -f "$ANSWER_FILE"
	fi
}

trap cleanup EXIT
trap 'exit 130' HUP INT TERM

require_root() {
	[ "$(id -u)" -eq 0 ] || die "Run this script as root."
}

root_device() {
	root_source=$(awk '$2 == "/" { print $1; exit }' /proc/mounts)
	readlink -f "$root_source" 2>/dev/null || printf '%s\n' "$root_source"
}

running_from_target_disk() {
	case "$(root_device)" in
		"$TARGET_DISK"[0-9]*|"$TARGET_DISK"p[0-9]*) return 0 ;;
		*) return 1 ;;
	esac
}

set_sshd_option() {
	config_file=$1
	option_name=$2
	option_value=$3

	[ -f "$config_file" ] || die "Missing SSH configuration: $config_file"
	if grep -Eq "^[#[:space:]]*${option_name}[[:space:]]+" "$config_file"; then
		sed -i "s|^[#[:space:]]*${option_name}[[:space:]].*|${option_name} ${option_value}|" "$config_file"
	else
		printf '%s %s\n' "$option_name" "$option_value" >> "$config_file"
	fi
}

find_network_interface() {
	interface=$(ip route 2>/dev/null | awk '$1 == "default" { print $5; exit }')
	if [ -z "$interface" ]; then
		for candidate in /sys/class/net/*; do
			[ -e "$candidate" ] || continue
			candidate=${candidate##*/}
			[ "$candidate" = "lo" ] && continue
			interface=$candidate
			break
		done
	fi
	[ -n "$interface" ] || die "No network interface was found."
	printf '%s\n' "$interface"
}

ensure_live_network() {
	network_interface=$1
	if ip route 2>/dev/null | grep -q '^default ' \
		&& nslookup mirrors.alpinelinux.org >/dev/null 2>&1; then
		log "Live ISO network is already online."
		return 0
	fi

	command -v setup-interfaces >/dev/null 2>&1 || die "setup-interfaces is missing."
	log "Bringing up DHCP networking on the live ISO."
	setup-interfaces -ar

	ip route 2>/dev/null | grep -q '^default ' || die "DHCP did not create a default route."
	nslookup mirrors.alpinelinux.org >/dev/null 2>&1 || die "DNS is unavailable in the live ISO."
	log "Live ISO network is online on $network_interface."
}

generate_root_password() {
	command -v od >/dev/null 2>&1 || die "od is required to generate a random root password."
	command -v awk >/dev/null 2>&1 || die "awk is required to generate a random root password."
	alphabet='ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
	password_valid=0
	attempt=1
	while [ "$attempt" -le 10 ]; do
		root_password=$(od -An -N32 -tu1 /dev/urandom | awk -v alphabet="$alphabet" '
			{
				for (i = 1; i <= NF && length(password) < 12; i++) {
					if ($i < 228)
						password = password substr(alphabet, ($i % 57) + 1, 1)
				}
			}
			END { print password }
		')

		has_upper=0
		has_lower=0
		has_digit=0
		case "$root_password" in *[A-Z]*) has_upper=1 ;; esac
		case "$root_password" in *[a-z]*) has_lower=1 ;; esac
		case "$root_password" in *[0-9]*) has_digit=1 ;; esac
		if [ "${#root_password}" -eq 12 ] && [ "$has_upper$has_lower$has_digit" = "111" ]; then
			password_valid=1
			break
		fi
		attempt=$((attempt + 1))
	done
	[ "$password_valid" -eq 1 ] || die "Random root password generation failed validation."
	printf 'root:%s\n' "$root_password" | chpasswd
	log "A random 12-character root password with uppercase, lowercase, and digits was generated automatically."
}

discover_aliyun_mirror() {
	command -v wget >/dev/null 2>&1 || die "wget is required in the live ISO."
	mirror_list=$(wget -qO- "$MIRROR_LIST_URL") || die "Cannot download Alpine mirror list."

	ALIYUN_MIRROR=$(printf '%s\n' "$mirror_list" | awk '
		/^https?:\/\/mirrors\.aliyun\.com\/alpine\/?$/ { print; exit }
	')
	[ -n "$ALIYUN_MIRROR" ] || die "Aliyun Alpine mirror was not found in the current mirror list."

	ALIYUN_MIRROR_NUMBER=$(printf '%s\n' "$mirror_list" | awk '
		BEGIN { n = 0 }
		/^https?:\/\// {
			n++
			if ($0 ~ /^https?:\/\/mirrors\.aliyun\.com\/alpine\/?$/) {
				print n
				exit
			}
		}
	')

	log "Aliyun mirror confirmed: $ALIYUN_MIRROR"
	log "Current mirror-list number: $ALIYUN_MIRROR_NUMBER (informational only)"
	log "The installer will use the confirmed URL, not the changeable number."
}

mount_installed_root() {
	TARGET_ROOT="/mnt/aliyun-alpine-installed"
	mkdir -p "$TARGET_ROOT"

	for partition in "$TARGET_DISK"[0-9]* "$TARGET_DISK"p[0-9]*; do
		[ -b "$partition" ] || continue
		if mount -o rw "$partition" "$TARGET_ROOT" 2>/dev/null; then
			if [ -f "$TARGET_ROOT/etc/alpine-release" ] && [ -f "$TARGET_ROOT/etc/fstab" ]; then
				TARGET_MOUNTED=1
				log "Installed root filesystem found on $partition."
				return 0
			fi
			umount "$TARGET_ROOT"
		fi
	done

	die "Installation returned, but no installed Alpine root filesystem was found on $TARGET_DISK."
}

write_postboot_script() {
	mkdir -p "$TARGET_ROOT/usr/local/sbin"
	mkdir -p "$TARGET_ROOT/etc/local.d"
	mkdir -p "$TARGET_ROOT/etc/runlevels/default"
	mkdir -p "$TARGET_ROOT$STATE_DIR"

	cat > "$TARGET_ROOT/usr/local/sbin/aliyun-alpine-postboot" <<'POSTBOOT'
#!/bin/sh

set -eu

TARGET_DISK="/dev/vda"
EXPECTED_BRANCH="v3.23"
STATE_DIR="/var/lib/aliyun-alpine-deploy"
LIVE_BOOT_ID_FILE="$STATE_DIR/live-boot-id"
COMPLETE_FILE="$STATE_DIR/complete"
STATUS_FILE="$STATE_DIR/status"
PASSWORD_FILE="$STATE_DIR/root-password"
POSTBOOT_COMPLETE=0

log() {
	printf '%s\n' "[aliyun-alpine-postboot] $*"
}

die() {
	printf '%s\n' "[aliyun-alpine-postboot] ERROR: $*" >&2
	exit 1
}

record_exit_status() {
	exit_code=$1
	if [ "$exit_code" -ne 0 ] && [ "$POSTBOOT_COMPLETE" -ne 1 ]; then
		printf '%s\n' "failed" > "$STATUS_FILE"
		printf '%s\n' "[aliyun-alpine-postboot] Configuration failed with exit code $exit_code." >&2
	fi
}

trap 'record_exit_status "$?"' 0

root_source=$(awk '$2 == "/" { print $1; exit }' /proc/mounts)
root_device=$(readlink -f "$root_source" 2>/dev/null || printf '%s\n' "$root_source")
case "$root_device" in
	"$TARGET_DISK"[0-9]*|"$TARGET_DISK"p[0-9]*) ;;
	*) die "Root filesystem is $root_device, not an installed $TARGET_DISK partition. Refusing post-install configuration." ;;
esac

[ -f "$LIVE_BOOT_ID_FILE" ] || die "Missing pre-reboot boot ID marker."
live_boot_id=$(cat "$LIVE_BOOT_ID_FILE")
current_boot_id=$(cat /proc/sys/kernel/random/boot_id)
[ "$current_boot_id" != "$live_boot_id" ] || die "The machine has not rebooted since disk installation."

release=$(cut -d. -f1,2 /etc/alpine-release)
branch="v$release"
[ "$branch" = "$EXPECTED_BRANCH" ] || die "Expected Alpine $EXPECTED_BRANCH, found $branch."

log "Reboot boundary verified. Running from $root_device with boot ID $current_boot_id."

[ -f "$PASSWORD_FILE" ] || die "Generated root password was not staged on the installed system."
generated_root_password=$(cat "$PASSWORD_FILE")
[ "${#generated_root_password}" -eq 12 ] || die "Staged root password is invalid."

# Equivalent to setup-dns with a blank DNS domain name.
mkdir -p /etc/udhcpc
touch /etc/udhcpc/udhcpc.conf
sed -i '/^[[:space:]]*RESOLV_CONF=/d' /etc/udhcpc/udhcpc.conf
printf '%s\n' 'RESOLV_CONF="no"' >> /etc/udhcpc/udhcpc.conf

cat > /etc/resolv.conf <<'DNS_EOF'
nameserver 1.1.1.1
nameserver 8.8.8.8
DNS_EOF

if grep -Eq '^(search|domain)[[:space:]]' /etc/resolv.conf; then
	die "DNS search/domain line unexpectedly exists."
fi
grep -Fxq 'RESOLV_CONF="no"' /etc/udhcpc/udhcpc.conf \
	|| die "udhcpc DNS persistence setting was not saved."
grep -Fxq 'nameserver 1.1.1.1' /etc/resolv.conf \
	|| die "Primary DNS server was not saved."
grep -Fxq 'nameserver 8.8.8.8' /etc/resolv.conf \
	|| die "Secondary DNS server was not saved."
nslookup mirrors.aliyun.com >/dev/null 2>&1 || die "DNS resolution failed after configuration."
log "DNS configured persistently: blank domain, nameservers 1.1.1.1 and 8.8.8.8."

cat > /etc/apk/repositories <<EOF
http://mirrors.aliyun.com/alpine/$branch/main
http://mirrors.aliyun.com/alpine/$branch/community
EOF

apk update
apk add curl vim
log "Aliyun main/community repositories configured; curl and vim installed."

set_sshd_option() {
	config_file=$1
	option_name=$2
	option_value=$3
	if grep -Eq "^[#[:space:]]*${option_name}[[:space:]]+" "$config_file"; then
		sed -i "s|^[#[:space:]]*${option_name}[[:space:]].*|${option_name} ${option_value}|" "$config_file"
	else
		printf '%s %s\n' "$option_name" "$option_value" >> "$config_file"
	fi
}

set_sshd_option /etc/ssh/sshd_config PermitRootLogin yes
set_sshd_option /etc/ssh/sshd_config PasswordAuthentication yes
rc-update add sshd default >/dev/null 2>&1 || true
rc-service sshd restart >/dev/null 2>&1 || rc-service sshd start
log "OpenSSH is running with root password login enabled, matching the tutorial."

{
	printf 'completed_at=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
	printf 'root_device=%s\n' "$root_device"
	printf 'alpine_branch=%s\n' "$branch"
	printf 'dns=%s\n' '1.1.1.1 8.8.8.8'
	printf 'mirror=%s\n' 'http://mirrors.aliyun.com/alpine/'
} > "$COMPLETE_FILE"
chmod 600 "$COMPLETE_FILE" "$PASSWORD_FILE"
printf '%s\n' "complete" > "$STATUS_FILE"
POSTBOOT_COMPLETE=1

rm -f /etc/local.d/aliyun-alpine-postboot.start
log "Deployment complete. One-time post-boot service disabled."
log "Generated root password: $generated_root_password"
log "Password file: $PASSWORD_FILE (mode 600)"
printf '\nROOT PASSWORD: %s\n\n' "$generated_root_password" > /dev/console 2>/dev/null || true
POSTBOOT

	chmod 700 "$TARGET_ROOT/usr/local/sbin/aliyun-alpine-postboot"

	cat > "$TARGET_ROOT/etc/local.d/aliyun-alpine-postboot.start" <<'LOCAL_EOF'
#!/bin/sh

LOG_FILE="/var/log/aliyun-alpine-postboot.log"
STATUS_FILE="/var/lib/aliyun-alpine-deploy/status"
MAX_ATTEMPTS=5
attempt=1
last_exit=1

touch "$LOG_FILE" || exit 1
chmod 600 "$LOG_FILE" || exit 1
exec >> "$LOG_FILE" 2>&1

while [ "$attempt" -le "$MAX_ATTEMPTS" ]; do
	printf '%s\n' "[aliyun-alpine-postboot] Starting attempt $attempt of $MAX_ATTEMPTS."
	if /usr/local/sbin/aliyun-alpine-postboot; then
		exit 0
	else
		last_exit=$?
	fi

	printf '%s\n' "[aliyun-alpine-postboot] Attempt $attempt failed with exit code $last_exit."
	attempt=$((attempt + 1))
	if [ "$attempt" -le "$MAX_ATTEMPTS" ]; then
		sleep 10
	fi
done

printf '%s\n' "failed" > "$STATUS_FILE"
printf '%s\n' "[aliyun-alpine-postboot] All $MAX_ATTEMPTS attempts failed."
exit "$last_exit"
LOCAL_EOF
	chmod 700 "$TARGET_ROOT/etc/local.d/aliyun-alpine-postboot.start"
	ln -sf /etc/init.d/local "$TARGET_ROOT/etc/runlevels/default/local"

	cat /proc/sys/kernel/random/boot_id > "$TARGET_ROOT$STATE_DIR/live-boot-id"
	printf '%s\n' "pending-reboot" > "$TARGET_ROOT$STATE_DIR/status"
}

install_from_live_iso() {
	require_root
	printf '%s\n' "$DEPLOY_HOSTNAME" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$' \
		|| die "Invalid DEPLOY_HOSTNAME: $DEPLOY_HOSTNAME"
	command -v setup-alpine >/dev/null 2>&1 || die "setup-alpine is missing; this is not the Alpine virt ISO environment."
	command -v chpasswd >/dev/null 2>&1 || die "chpasswd is missing."
	[ -b "$TARGET_DISK" ] || die "$TARGET_DISK is not a block device."
	[ -f /etc/alpine-release ] || die "Cannot identify the Alpine release."
	live_release=$(cat /etc/alpine-release)
	case "$live_release" in
		3.23.*) ;;
		*) die "This script requires the Alpine 3.23 virt ISO; found $live_release." ;;
	esac

	if running_from_target_disk; then
		die "Already running from an installed $TARGET_DISK partition; refusing to erase it."
	fi

	log "Automatic mode: permanently erasing $TARGET_DISK and installing Alpine $EXPECTED_BRANCH without an interactive confirmation."

	network_interface=$(find_network_interface)
	ensure_live_network "$network_interface"
	discover_aliyun_mirror
	generate_root_password
	log "Using DHCP interface: $network_interface"

	ANSWER_FILE=$(mktemp /tmp/aliyun-alpine-answer.XXXXXX)
	cat > "$ANSWER_FILE" <<EOF
KEYMAPOPTS="us us"
HOSTNAMEOPTS="$DEPLOY_HOSTNAME"
DEVDOPTS="mdev"
INTERFACESOPTS="auto lo
iface lo inet loopback

auto $network_interface
iface $network_interface inet dhcp
    hostname $DEPLOY_HOSTNAME
"
TIMEZONEOPTS="$DEPLOY_TIMEZONE"
PROXYOPTS="none"
MIRRORS="$ALIYUN_MIRROR"
export MIRRORS
APKREPOSOPTS="-1"
USEROPTS="none"
ROOTSSHKEY="none"
SSHDOPTS="openssh"
NTPOPTS="busybox"
ERASE_DISKS="$TARGET_DISK"
export ERASE_DISKS
DISKOPTS="-m sys $TARGET_DISK"
LBUOPTS="none"
APKCACHEOPTS="none"
EOF

	log "Starting unattended setup-alpine installation."
	log "ERASE_DISKS is pinned to $TARGET_DISK; no second erase prompt will appear."
	setup-alpine -e -f "$ANSWER_FILE"

	sync
	mount_installed_root

	installed_release=$(cat "$TARGET_ROOT/etc/alpine-release")
	case "$installed_release" in
		3.23.*) ;;
		*) die "Expected Alpine 3.23.x after installation, found $installed_release." ;;
	esac

	root_hash=$(awk -F: '$1 == "root" { print $2 }' "$TARGET_ROOT/etc/shadow")
	case "$root_hash" in
		''|'!'|'*') die "Installed root account does not have a usable password hash." ;;
	esac

	set_sshd_option "$TARGET_ROOT/etc/ssh/sshd_config" PermitRootLogin yes
	set_sshd_option "$TARGET_ROOT/etc/ssh/sshd_config" PasswordAuthentication yes
	write_postboot_script
	printf '%s\n' "$root_password" > "$TARGET_ROOT$STATE_DIR/root-password"
	chmod 600 "$TARGET_ROOT$STATE_DIR/root-password"

	printf '%s\n' "installed_release=$installed_release" > "$TARGET_ROOT$STATE_DIR/install-info"
	printf '%s\n' "target_disk=$TARGET_DISK" >> "$TARGET_ROOT$STATE_DIR/install-info"
	printf '%s\n' "mirror=$ALIYUN_MIRROR" >> "$TARGET_ROOT$STATE_DIR/install-info"

	sync
	umount "$TARGET_ROOT"
	TARGET_MOUNTED=0
	TARGET_ROOT=""

	log "Disk installation and post-boot staging completed successfully."
	log "Generated root password (save it before the reboot): $root_password"
	log "A reboot is mandatory. The post-boot stage will refuse to run without it."
	log "Rebooting now..."
	sleep 3
	trap - EXIT HUP INT TERM
	reboot
	die "Automatic reboot failed. Run reboot manually before any further configuration."
}

install_from_live_iso
