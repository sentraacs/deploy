#!/usr/bin/env bash
set -euo pipefail

OVPN_DIR="/etc/openvpn"
OVPN_CONF="${OVPN_DIR}/openvpn.conf"
CCD_DIR="${OVPN_DIR}/ccd"
PASSWD_DB="${OVPN_DIR}/users.passwd"

OVPN_GW="${OVPN_GATEWAY:-10.240.20.1}"
OVPN_NET="${OVPN_NETWORK:-10.240.20.0}"
OVPN_CIDR="${OVPN_SUBNET:-10.240.20.0/24}"

mkdir -p "${OVPN_DIR}" "${CCD_DIR}" /dev/net
if [[ ! -c /dev/net/tun ]]; then
    mknod /dev/net/tun c 10 200 || true
fi

touch "${PASSWD_DB}" "${OVPN_DIR}/ipp.txt"
chmod 777 "${OVPN_DIR}"
chmod 777 "${CCD_DIR}"
chmod 666 "${PASSWD_DB}"

# Non-destructive PKI + server config initialization on first run
if [[ ! -f "${OVPN_CONF}" ]]; then
    echo "[OpenVPN] Initializing PKI & MikroTik user/pass config (${OVPN_CIDR}, TCP 1194)..."

    if [[ ! -f "${OVPN_DIR}/ca.crt" || ! -f "${OVPN_DIR}/ca.key" ]]; then
        openssl req -x509 -newkey rsa:2048 -nodes \
            -keyout "${OVPN_DIR}/ca.key" \
            -out "${OVPN_DIR}/ca.crt" \
            -days 3650 \
            -subj "/CN=SentraACS-VPN-CA/O=SentraACS"
        chmod 600 "${OVPN_DIR}/ca.key"
    fi

    if [[ ! -f "${OVPN_DIR}/server.crt" || ! -f "${OVPN_DIR}/server.key" ]]; then
        cat > /tmp/server_ext.cnf <<'EOF'
[v3_server]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
EOF
        openssl req -newkey rsa:2048 -nodes \
            -keyout "${OVPN_DIR}/server.key" \
            -out /tmp/server.csr \
            -subj "/CN=sentraacs-openvpn/O=SentraACS"
        openssl x509 -req -in /tmp/server.csr \
            -CA "${OVPN_DIR}/ca.crt" -CAkey "${OVPN_DIR}/ca.key" -CAcreateserial \
            -out "${OVPN_DIR}/server.crt" -days 3650 \
            -extfile /tmp/server_ext.cnf -extensions v3_server
        rm -f /tmp/server.csr /tmp/server_ext.cnf
        chmod 600 "${OVPN_DIR}/server.key"
    fi

    if [[ ! -f "${OVPN_DIR}/dh.pem" ]]; then
        openssl dhparam -dsaparam -out "${OVPN_DIR}/dh.pem" 2048
    fi

    OVPN_VER="$(openvpn --version 2>&1 | head -n1 | grep -oE '[0-9]+\.[0-9]+' | head -n1 || echo "2.5")"
    CIPHER_BLOCK="cipher AES-256-CBC
auth SHA1
data-ciphers AES-256-CBC:AES-256-GCM
data-ciphers-fallback AES-256-CBC"
    if [[ "${OVPN_VER}" == 2.4* ]]; then
        CIPHER_BLOCK="cipher AES-256-CBC
auth SHA1
ncp-ciphers AES-256-CBC:AES-256-GCM"
    fi

    cat > "${OVPN_CONF}" <<EOF
port 1194
proto tcp-server
dev tun0
topology subnet
server ${OVPN_NET} 255.255.255.0
ifconfig-pool-persist ${OVPN_DIR}/ipp.txt
client-config-dir ${CCD_DIR}

ca ${OVPN_DIR}/ca.crt
cert ${OVPN_DIR}/server.crt
key ${OVPN_DIR}/server.key
dh ${OVPN_DIR}/dh.pem

${CIPHER_BLOCK}

verify-client-cert none
username-as-common-name
script-security 3
auth-user-pass-verify /usr/local/bin/auth-check.sh via-file

keepalive 10 60
persist-key
persist-tun
status ${OVPN_DIR}/openvpn-status.log 10
verb 3
EOF
    echo "[OpenVPN] Initialized ${OVPN_CONF} (OpenVPN ${OVPN_VER})."
else
    echo "[OpenVPN] Existing configuration preserved at ${OVPN_CONF}."
fi

chmod 600 "${OVPN_DIR}/ca.key" "${OVPN_DIR}/server.key" 2>/dev/null || true

# Migrate persisted openvpn.conf & ipp.txt from legacy 172.16.20.0/24 to managed OVPN_NET
if [[ -f "${OVPN_CONF}" ]]; then
    sed -i "s|^server 172\.16\.20\.0 255\.255\.255\.0|server ${OVPN_NET} 255.255.255.0|" "${OVPN_CONF}"
fi
if [[ -f "${OVPN_DIR}/ipp.txt" ]] && grep -q '172\.16\.20\.' "${OVPN_DIR}/ipp.txt" 2>/dev/null; then
    sed -i '/172\.16\.20\./d' "${OVPN_DIR}/ipp.txt"
fi

sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true

# Forward FreeRADIUS Auth/Acct (1812/1813 UDP) from MikroTik VPN clients to sentraacs-freeradius (172.29.20.3)
# NOTE: No MASQUERADE on 1812/1813 so FreeRADIUS sees the router's true VPN IP for radius.nas lookup.
RAD_HOST_IP="${RADIUS_VPN_NET_IP:-172.29.20.3}"
iptables -t nat -C PREROUTING -i tun0 -d "${OVPN_GW}" -p udp --dport 1812 -j DNAT --to-destination "${RAD_HOST_IP}:1812" 2>/dev/null || \
    iptables -t nat -A PREROUTING -i tun0 -d "${OVPN_GW}" -p udp --dport 1812 -j DNAT --to-destination "${RAD_HOST_IP}:1812"
iptables -t nat -C PREROUTING -i tun0 -d "${OVPN_GW}" -p udp --dport 1813 -j DNAT --to-destination "${RAD_HOST_IP}:1813" 2>/dev/null || \
    iptables -t nat -A PREROUTING -i tun0 -d "${OVPN_GW}" -p udp --dport 1813 -j DNAT --to-destination "${RAD_HOST_IP}:1813"

# Optional CWMP (TCP 7547) & HTTP/HTTPS Portal/API (TCP 80 -> 8080 sentraacs-app) over VPN gateway
APP_VPN_IP="${APP_VPN_NET_IP:-172.29.20.4}"
iptables -t nat -C PREROUTING -i tun0 -d "${OVPN_GW}" -p tcp --dport 8080 -j DNAT --to-destination "${APP_VPN_IP}:8080" 2>/dev/null || \
    iptables -t nat -A PREROUTING -i tun0 -d "${OVPN_GW}" -p tcp --dport 8080 -j DNAT --to-destination "${APP_VPN_IP}:8080"
iptables -t nat -C POSTROUTING -d "${APP_VPN_IP}" -p tcp --dport 8080 -j MASQUERADE 2>/dev/null || \
    iptables -t nat -A POSTROUTING -d "${APP_VPN_IP}" -p tcp --dport 8080 -j MASQUERADE
iptables -t nat -C POSTROUTING -s "${APP_VPN_IP}" -o tun0 -j MASQUERADE 2>/dev/null || \
    iptables -t nat -A POSTROUTING -s "${APP_VPN_IP}" -o tun0 -j MASQUERADE

iptables -C FORWARD -i tun0 -j ACCEPT 2>/dev/null || iptables -A FORWARD -i tun0 -j ACCEPT
iptables -C FORWARD -o tun0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -o tun0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
iptables -C FORWARD -i eth+ -o tun0 -d "${OVPN_CIDR}" -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -i eth+ -o tun0 -d "${OVPN_CIDR}" -j ACCEPT

normalize_tunnel_cidr() {
    case "$1" in
        */*) printf '%s\n' "$1" ;;
        *) printf '%s/32\n' "$1" ;;
    esac
}

WARNED_CONFLICTS=" "

cidr_overlaps_local_eth() {
    local target_cidr="$1"
    ip -4 route show proto kernel scope link 2>/dev/null | awk -v target="${target_cidr}" '
        function ip2int(ip,   o) {
            if (split(ip, o, ".") != 4) return -1
            return ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4]
        }
        function pow2(n,   r, i) {
            r = 1
            for (i = 0; i < n; i++) r *= 2
            return r
        }
        function bounds(c, b,   p, plen, sz, n, base) {
            split(c, p, "/")
            n = ip2int(p[1])
            if (n < 0) return 0
            plen = (p[2] == "" ? 32 : p[2] + 0)
            if (plen < 0 || plen > 32) return 0
            sz = pow2(32 - plen)
            base = int(n / sz) * sz
            b[1] = base
            b[2] = base + sz - 1
            return 1
        }
        BEGIN {
            if (!bounds(target, tb)) exit 2
            hit = 0
        }
        {
            is_eth = 0
            for (i = 1; i <= NF; i++) {
                if ($i == "dev" && $(i+1) ~ /^eth/) { is_eth = 1; break }
            }
            if (!is_eth) next
            if (bounds($1, lb) && tb[1] <= lb[2] && lb[1] <= tb[2]) {
                hit = 1
                exit 0
            }
        }
        END { exit (hit ? 0 : 1) }
    '
}

sync_ovpn_runtime() {
    set +e
    local desired=" "
    local routes_file="${OVPN_DIR}/routes.conf"
    if [[ -f "${routes_file}" ]]; then
        while IFS= read -r line || [[ -n "${line}" ]]; do
            set -- ${line}
            local peer="${1:-}"
            local cidr="${2:-}"
            [[ -z "${peer}" || -z "${cidr}" ]] && continue
            [[ "${peer}" == \#* ]] && continue
            if [[ ! "${peer}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
                continue
            fi
            if [[ ! "${cidr}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([89]|[12][0-9]|3[0-2])$ ]]; then
                continue
            fi
            if cidr_overlaps_local_eth "${cidr}"; then
                if [[ "${WARNED_CONFLICTS}" != *" ${cidr} "* ]]; then
                    echo "[WARN] Skipping routed subnet ${cidr}: overlaps local container eth* subnet" >&2
                    WARNED_CONFLICTS="${WARNED_CONFLICTS}${cidr} "
                fi
                continue
            fi
            local dev=""
            dev="$(ip -o route get "${peer}" 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n1)"
            if [[ "${dev}" == tun* ]]; then
                desired="${desired}${cidr} "
                ip route replace "${cidr}" dev "${dev}" proto 77 2>/dev/null || true
            fi
        done < "${routes_file}"
    fi

    for existing in $(ip -4 route show proto 77 2>/dev/null | awk '{print $1}'); do
        local norm=""
        norm="$(normalize_tunnel_cidr "${existing}")"
        if [[ "${desired}" != *" ${norm} "* ]]; then
            ip route del "${existing}" proto 77 2>/dev/null || true
        fi
    done

    local cwmp_ip=""
    cwmp_ip="$(getent hosts rustacs 2>/dev/null | awk '{print $1; exit}')"
    if [[ -z "${cwmp_ip}" ]]; then
        cwmp_ip="$(getent hosts sentra-cwmp 2>/dev/null | awk '{print $1; exit}')"
    fi
    if [[ -z "${cwmp_ip}" ]]; then
        cwmp_ip="$(getent hosts genieacs-cwmp 2>/dev/null | awk '{print $1; exit}')"
    fi
    if [[ -n "${cwmp_ip}" ]]; then
        iptables -t nat -S PREROUTING 2>/dev/null | grep -E -- "-i tun0 .*-d ${OVPN_GW}(/32)? .*-p tcp .*--dport 7547 .*--to-destination " | while IFS= read -r rule; do
            old_dst="${rule##*--to-destination }"
            old_dst="${old_dst%% *}"
            old_ip="${old_dst%:7547}"
            if [[ -n "${old_ip}" && "${old_ip}" != "${cwmp_ip}" ]]; then
                iptables -t nat -D PREROUTING -i tun0 -d "${OVPN_GW}" -p tcp --dport 7547 -j DNAT --to-destination "${old_dst}" 2>/dev/null || true
                iptables -t nat -D POSTROUTING -d "${old_ip}" -p tcp --dport 7547 -j MASQUERADE 2>/dev/null || true
                iptables -t nat -D POSTROUTING -s "${old_ip}" -o tun0 -j MASQUERADE 2>/dev/null || true
            fi
        done
        iptables -t nat -C PREROUTING -i tun0 -d "${OVPN_GW}" -p tcp --dport 7547 -j DNAT --to-destination "${cwmp_ip}:7547" 2>/dev/null || \
            iptables -t nat -A PREROUTING -i tun0 -d "${OVPN_GW}" -p tcp --dport 7547 -j DNAT --to-destination "${cwmp_ip}:7547"
        iptables -t nat -C POSTROUTING -d "${cwmp_ip}" -p tcp --dport 7547 -j MASQUERADE 2>/dev/null || \
            iptables -t nat -A POSTROUTING -d "${cwmp_ip}" -p tcp --dport 7547 -j MASQUERADE
        iptables -t nat -C POSTROUTING -s "${cwmp_ip}" -o tun0 -j MASQUERADE 2>/dev/null || \
            iptables -t nat -A POSTROUTING -s "${cwmp_ip}" -o tun0 -j MASQUERADE
    fi
}

sync_ovpn_runtime
(while true; do sleep 15; sync_ovpn_runtime; done) </dev/null >/dev/null 2>&1 &

echo "[OpenVPN] Starting server on 1194/tcp (${OVPN_CIDR}, Gateway ${OVPN_GW}, RADIUS DNAT -> ${RAD_HOST_IP})..."
exec openvpn --config "${OVPN_CONF}"
