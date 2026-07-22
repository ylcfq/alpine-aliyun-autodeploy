#!/bin/sh

# Install Xray if needed, then configure it as a VLESS REALITY listener.
# Credentials are generated on the server and are never committed to Git.

set -eu

XRAY="${XRAY:-/usr/local/bin/xray}"
CONFIG="/etc/xray/config.json"
TARGET="${TARGET:-www.apple.com:443}"
SNI="${SNI:-www.apple.com}"
CLIENT_LABEL="${CLIENT_LABEL:-Alpine-JP-REALITY}"
TMP_DIR=""

log() {
	printf '%s\n' "[xray-reality] $*"
}

die() {
	printf '%s\n' "[xray-reality] ERROR: $*" >&2
	exit 1
}

cleanup() {
	if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
		rm -rf "$TMP_DIR"
	fi
}

trap cleanup EXIT

ensure_command() {
	command_name=$1
	package_name=$2
	if ! command -v "$command_name" >/dev/null 2>&1; then
		log "$command_name is missing; installing $package_name"
		command -v apk >/dev/null 2>&1 || die 'apk is required to install dependencies'
		apk add --no-cache "$package_name"
	fi
	command -v "$command_name" >/dev/null 2>&1 || die "$command_name is still unavailable"
}

port_443_in_use() {
	if command -v ss >/dev/null 2>&1; then
		ss -H -ltn 2>/dev/null | grep -Eq '[^[:space:]]*:443([[:space:]]|$)'
		return $?
	fi
	if command -v netstat >/dev/null 2>&1; then
		netstat -lnt 2>/dev/null | grep -Eq '[^[:space:]]*:443([[:space:]]|$)'
		return $?
	fi
	return 2
}

install_xray_if_missing() {
	[ -x "$XRAY" ] && return 0

	case "$(uname -m)" in
		x86_64|amd64) machine='64' ;;
		aarch64|arm64) machine='arm64-v8a' ;;
		armv7|armv7l) machine='arm32-v7a' ;;
		armv6l) machine='arm32-v6' ;;
		armv5tel) machine='arm32-v5' ;;
		*) die "unsupported CPU architecture: $(uname -m)" ;;
	esac

	log 'Xray is missing; downloading the latest official Xray release'
	latest_tag=$(curl -4fsSL --max-time 20 \
		https://api.github.com/repos/XTLS/Xray-core/releases/latest |
		sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
	[ -n "$latest_tag" ] || die 'could not determine the latest Xray release'

	archive="Xray-linux-$machine.zip"
	base_url="https://github.com/XTLS/Xray-core/releases/download/$latest_tag/$archive"
	TMP_DIR=$(mktemp -d /tmp/xray-install.XXXXXX)
	curl -4fL --retry 3 --max-time 120 "$base_url" -o "$TMP_DIR/$archive" \
		|| die 'failed to download the Xray archive'
	curl -4fsSL --max-time 30 "$base_url.dgst" -o "$TMP_DIR/$archive.dgst" \
		|| die 'failed to download the Xray checksum'

	expected_sum=$(awk -F '= ' '/256=/{print $2; exit}' "$TMP_DIR/$archive.dgst" | tr -d '[:space:]')
	actual_sum=$(sha256sum "$TMP_DIR/$archive" | awk '{print $1}')
	[ -n "$expected_sum" ] || die 'Xray checksum file has no SHA-256 entry'
	[ "$expected_sum" = "$actual_sum" ] || die 'Xray archive SHA-256 verification failed'

	unzip -q "$TMP_DIR/$archive" -d "$TMP_DIR/extracted" \
		|| die 'failed to extract the Xray archive'
	[ -f "$TMP_DIR/extracted/xray" ] || die 'Xray binary was not present in the archive'
	mkdir -p "$(dirname "$XRAY")"
	install -m 0755 "$TMP_DIR/extracted/xray" "$XRAY"
	log "Installed Xray release $latest_tag"
}

show_port_443() {
	if command -v ss >/dev/null 2>&1; then
		ss -lntp 2>/dev/null | grep ':443' || true
	elif command -v netstat >/dev/null 2>&1; then
		netstat -lntp 2>/dev/null | grep ':443' || true
	fi
}

[ "$(id -u)" -eq 0 ] || die 'run this script as root'
[ -f /etc/alpine-release ] || die 'this script requires Alpine Linux'

ensure_command openssl openssl
ensure_command setcap libcap-utils
ensure_command getcap libcap-utils
ensure_command ss iproute2
ensure_command curl curl
ensure_command unzip unzip
ensure_command sha256sum busybox
install_xray_if_missing
[ -x "$XRAY" ] || die "Xray is not installed at $XRAY"

echo '[1/8] Pre-check'
if [ -f /etc/init.d/xray ] && rc-service xray status >/dev/null 2>&1; then
	die 'Xray is already running; refusing to overwrite its credentials'
fi

if port_443_in_use; then
	echo 'ERROR: TCP port 443 is already occupied.' >&2
	show_port_443
	exit 1
else
	port_status=$?
	[ "$port_status" -eq 2 ] && die 'neither ss nor netstat can inspect TCP port 443'
fi

SERVER_IP="${SERVER_IP:-}"
if [ -z "$SERVER_IP" ]; then
	SERVER_IP=$(curl -4fsS --max-time 10 https://api.ipify.org) \
		|| die 'could not detect the public IPv4 address; rerun with SERVER_IP=x.x.x.x'
fi
printf '%s\n' "$SERVER_IP" | grep -Eq '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' \
	|| die "invalid SERVER_IP: $SERVER_IP"

echo '[2/8] Generate credentials'
UUID="$($XRAY uuid)"
KEYPAIR="$($XRAY x25519)"

PRIVATE_KEY="$(printf '%s\n' "$KEYPAIR" | sed -n 's/^PrivateKey:[[:space:]]*//p')"
PUBLIC_KEY="$(printf '%s\n' "$KEYPAIR" |
	sed -n \
		-e 's/^Password (PublicKey):[[:space:]]*//p' \
		-e 's/^Password:[[:space:]]*//p' \
		-e 's/^PublicKey:[[:space:]]*//p' |
	head -n 1)"
SHORT_ID="$(openssl rand -hex 8)"

[ -n "$UUID" ] || die 'failed to generate UUID'
[ -n "$PRIVATE_KEY" ] || die 'failed to generate REALITY private key'
[ -n "$PUBLIC_KEY" ] || die 'failed to generate REALITY public key'
[ -n "$SHORT_ID" ] || die 'failed to generate REALITY short ID'

echo '[3/8] Create restricted service account'
grep -q '^xray:' /etc/group || addgroup -S xray
if ! id xray >/dev/null 2>&1; then
	NOLOGIN="/sbin/nologin"
	[ -x "$NOLOGIN" ] || NOLOGIN="/bin/false"
	adduser -S -D -H -s "$NOLOGIN" -G xray xray
fi

mkdir -p /etc/xray /var/log/xray /usr/local/share/xray
chown root:xray /etc/xray
chmod 0750 /etc/xray
chown xray:xray /var/log/xray
chmod 0750 /var/log/xray

STAMP="$(date +%Y%m%d-%H%M%S)"
[ ! -f "$CONFIG" ] || cp -p "$CONFIG" "${CONFIG}.bak.${STAMP}"
[ ! -f /etc/init.d/xray ] || cp -p /etc/init.d/xray "/etc/init.d/xray.bak.${STAMP}"

echo '[4/8] Write VLESS REALITY configuration'
cat > "$CONFIG" <<EOF
{
  "log": {
    "error": "/var/log/xray/error.log",
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "tag": "vless-reality",
      "listen": "0.0.0.0",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${UUID}",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "raw",
        "security": "reality",
        "rawSettings": {
          "acceptProxyProtocol": false,
          "header": {
            "type": "none"
          }
        },
        "realitySettings": {
          "show": false,
          "target": "${TARGET}",
          "xver": 0,
          "serverNames": [
            "${SNI}"
          ],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": [
            "${SHORT_ID}"
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ],
        "routeOnly": true
      }
    }
  ],
  "outbounds": [
    {
      "tag": "direct",
      "protocol": "freedom"
    },
    {
      "tag": "block",
      "protocol": "blackhole"
    }
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {
        "type": "field",
        "protocol": [
          "bittorrent"
        ],
        "outboundTag": "block"
      },
      {
        "type": "field",
        "ip": [
          "0.0.0.0/8",
          "10.0.0.0/8",
          "100.64.0.0/10",
          "127.0.0.0/8",
          "169.254.0.0/16",
          "172.16.0.0/12",
          "192.168.0.0/16",
          "198.18.0.0/15",
          "224.0.0.0/4",
          "240.0.0.0/4",
          "::1/128",
          "fc00::/7",
          "fe80::/10"
        ],
        "outboundTag": "block"
      }
    ]
  }
}
EOF

chown root:xray "$CONFIG"
chmod 0640 "$CONFIG"
touch /var/log/xray/error.log /var/log/xray/xray.log
chown xray:xray /var/log/xray/error.log /var/log/xray/xray.log
chmod 0640 /var/log/xray/error.log /var/log/xray/xray.log

echo '[5/8] Validate configuration'
"$XRAY" run -test -config "$CONFIG"

echo '[6/8] Grant permission to listen on TCP 443'
setcap 'cap_net_bind_service=+ep' "$XRAY"
getcap "$XRAY"

echo '[7/8] Create OpenRC service'
cat > /etc/init.d/xray <<'SERVICE_EOF'
#!/sbin/openrc-run

name="Xray"
description="Xray VLESS REALITY service"

command="/usr/local/bin/xray"
command_args="run -config /etc/xray/config.json"
command_user="xray:xray"

pidfile="/run/${RC_SVCNAME}.pid"
command_background="yes"
start_stop_daemon_args="--stdout /var/log/xray/xray.log --stderr /var/log/xray/xray.log"

export XRAY_LOCATION_ASSET="/usr/local/share/xray"

depend() {
	need net
	after firewall
}

start_pre() {
	checkpath --directory --owner xray:xray --mode 0750 /var/log/xray
	"$command" run -test -config /etc/xray/config.json
}
SERVICE_EOF
chmod 0755 /etc/init.d/xray
rc-update add xray default >/dev/null

echo '[8/8] Save client information and start service'
cat > /root/xray-client.txt <<EOF
Address: ${SERVER_IP}
Port: 443
Protocol: VLESS
UUID: ${UUID}
Flow: xtls-rprx-vision
Encryption: none
Security: reality
Transport: TCP/RAW
SNI: ${SNI}
Fingerprint: chrome
REALITY public key: ${PUBLIC_KEY}
Short ID: ${SHORT_ID}
SpiderX: /

Import URI:
vless://${UUID}@${SERVER_IP}:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&spx=%2F&type=tcp&headerType=none#${CLIENT_LABEL}
EOF
chmod 0600 /root/xray-client.txt

rc-service xray start
sleep 2
rc-service xray status || {
	echo 'ERROR: Xray failed to start.' >&2
	tail -n 50 /var/log/xray/error.log || true
	tail -n 50 /var/log/xray/xray.log || true
	exit 1
}

if ! port_443_in_use; then
	echo 'ERROR: Xray started but TCP 443 is not listening.' >&2
	tail -n 50 /var/log/xray/error.log || true
	exit 1
fi

echo
echo '========== READY =========='
rc-service xray status
show_port_443
echo 'Client information saved at: /root/xray-client.txt'
echo 'Do not publish that file; it contains the private client credentials.'
echo '==========================='
