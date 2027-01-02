#!/usr/bin/env bash
set -euo pipefail

ACCEL_DIR="/etc/accel-ppp"
SSL_DIR="${ACCEL_DIR}/ssl"
SECRETS="${ACCEL_DIR}/chap-secrets"
CONF="${ACCEL_DIR}/accel-ppp.conf"

GW_IP="${ACCEL_GATEWAY:-10.240.21.1}"
SUBNET="${ACCEL_SUBNET:-10.240.21.0/24}"
POOL_PREFIX="${GW_IP%.*}"
SSTP_PORT="${ACCEL_SSTP_PORT:-8443}"
L2TP_PORT="${ACCEL_L2TP_PORT:-1701}"

mkdir -p "${ACCEL_DIR}" "${SSL_DIR}" /var/log/accel-ppp /run/accel-ppp
if [[ ! -c /dev/ppp ]]; then
    mknod /dev/ppp c 108 0 || true
fi

touch "${SECRETS}"
chmod 777 "${ACCEL_DIR}"
chmod 700 "${SSL_DIR}"
chmod 666 "${SECRETS}"

# Generate self-signed TLS certs for SSTP on first run
if [[ ! -f "${SSL_DIR}/ca.crt" || ! -f "${SSL_DIR}/ca.key" ]]; then
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "${SSL_DIR}/ca.key" \
        -out "${SSL_DIR}/ca.crt" \
        -days 3650 \
        -subj "/CN=SentraACS-SSTP-CA/O=SentraACS"
    chmod 600 "${SSL_DIR}/ca.key"
fi

if [[ ! -f "${SSL_DIR}/server.crt" || ! -f "${SSL_DIR}/server.key" ]]; then
    cat > /tmp/sstp_ext.cnf <<'EOF'
[v3_server]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
EOF
    openssl req -newkey rsa:2048 -nodes \
        -keyout "${SSL_DIR}/server.key" \
        -out /tmp/sstp_server.csr \
        -subj "/CN=sentraacs-accel-ppp/O=SentraACS"
    openssl x509 -req -in /tmp/sstp_server.csr \
        -CA "${SSL_DIR}/ca.crt" -CAkey "${SSL_DIR}/ca.key" -CAcreateserial \
        -out "${SSL_DIR}/server.crt" -days 3650 \
        -extfile /tmp/sstp_ext.cnf -extensions v3_server
    rm -f /tmp/sstp_server.csr /tmp/sstp_ext.cnf
    chmod 600 "${SSL_DIR}/server.key"
fi

# Always render fresh managed accel-ppp.conf matching env & ports
cat > "${CONF}" <<EOF
[modules]
log_file
l2tp
sstp
auth_mschap_v2
auth_mschap_v1
auth_chap_md5
auth_pap
chap-secrets
ippool

[core]
log-error=/var/log/accel-ppp/core.log
thread-count=2

[common]
single-session=replace

[client-ip-range]
0.0.0.0/0

[ppp]
verbose=1
min-mtu=1280
mtu=1400
mru=1400
ipv4=require
ipv6=deny
lcp-echo-interval=20
lcp-echo-failure=3
lcp-echo-timeout=120
mppe=prefer

[l2tp]
verbose=1
bind=0.0.0.0
port=${L2TP_PORT}
avp_permissive=1
hello-interval=60
timeout=60
rtimeout=5
retransmit=5
ip-pool=accel

[sstp]
verbose=1
bind=0.0.0.0
port=${SSTP_PORT}
accept=ssl
ssl-ca-file=${SSL_DIR}/ca.crt
ssl-pemfile=${SSL_DIR}/server.crt
ssl-keyfile=${SSL_DIR}/server.key
hello-interval=60
ip-pool=accel

[chap-secrets]
gw-ip-address=${GW_IP}
chap-secrets=${SECRETS}
encrypted=0

[ip-pool]
gw-ip-address=${GW_IP}
${POOL_PREFIX}.2-254,name=accel

[log]
log-file=/var/log/accel-ppp/accel-ppp.log
log-emerg=/var/log/accel-ppp/emerg.log
log-fail-file=/var/log/accel-ppp/auth-fail.log
copy=1
level=3

[cli]
verbose=1
tcp=127.0.0.1:2001
EOF

sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true

# Forward FreeRADIUS Auth/Acct (1812/1813 UDP) from SSTP/L2TP routers to sentraacs-freeradius (172.29.20.3)
# NOTE: No MASQUERADE on 1812/1813 so FreeRADIUS sees each router's true ${POOL_PREFIX}.x VPN IP.
RAD_HOST_IP="${RADIUS_VPN_NET_IP:-172.29.20.3}"
iptables -t nat -C PREROUTING -i ppp+ -d "${GW_IP}" -p udp --dport 1812 -j DNAT --to-destination "${RAD_HOST_IP}:1812" 2>/dev/null || \
    iptables -t nat -A PREROUTING -i ppp+ -d "${GW_IP}" -p udp --dport 1812 -j DNAT --to-destination "${RAD_HOST_IP}:1812"
iptables -t nat -C PREROUTING -i ppp+ -d "${GW_IP}" -p udp --dport 1813 -j DNAT --to-destination "${RAD_HOST_IP}:1813" 2>/dev/null || \
    iptables -t nat -A PREROUTING -i ppp+ -d "${GW_IP}" -p udp --dport 1813 -j DNAT --to-destination "${RAD_HOST_IP}:1813"

# HTTP Portal/API (TCP 8080) & SNMP/RouterOS API MASQUERADE from sentraacs-app (172.29.20.4) -> ppp+
APP_VPN_IP="${APP_VPN_NET_IP:-172.29.20.4}"
iptables -t nat -C PREROUTING -i ppp+ -d "${GW_IP}" -p tcp --dport 8080 -j DNAT --to-destination "${APP_VPN_IP}:8080" 2>/dev/null || \
    iptables -t nat -A PREROUTING -i ppp+ -d "${GW_IP}" -p tcp --dport 8080 -j DNAT --to-destination "${APP_VPN_IP}:8080"
iptables -t nat -C POSTROUTING -d "${APP_VPN_IP}" -p tcp --dport 8080 -j MASQUERADE 2>/dev/null || \
    iptables -t nat -A POSTROUTING -d "${APP_VPN_IP}" -p tcp --dport 8080 -j MASQUERADE
iptables -t nat -C POSTROUTING -s "${APP_VPN_IP}" -o ppp+ -j MASQUERADE 2>/dev/null || \
    iptables -t nat -A POSTROUTING -s "${APP_VPN_IP}" -o ppp+ -j MASQUERADE

iptables -C FORWARD -i ppp+ -j ACCEPT 2>/dev/null || iptables -A FORWARD -i ppp+ -j ACCEPT
iptables -C FORWARD -o ppp+ -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -o ppp+ -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
iptables -C FORWARD -i eth+ -o ppp+ -d "${SUBNET}" -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -i eth+ -o ppp+ -d "${SUBNET}" -j ACCEPT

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

sync_accel_runtime() {
    set +e
    local desired=" "
    local routes_file="${ACCEL_DIR}/routes.conf"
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
            if [[ "${dev}" == ppp* ]]; then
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
        iptables -t nat -S PREROUTING 2>/dev/null | grep -E -- "-i ppp\+ .*-d ${GW_IP}(/32)? .*-p tcp .*--dport 7547 .*--to-destination " | while IFS= read -r rule; do
            old_dst="${rule##*--to-destination }"
            old_dst="${old_dst%% *}"
            old_ip="${old_dst%:7547}"
            if [[ -n "${old_ip}" && "${old_ip}" != "${cwmp_ip}" ]]; then
                iptables -t nat -D PREROUTING -i ppp+ -d "${GW_IP}" -p tcp --dport 7547 -j DNAT --to-destination "${old_dst}" 2>/dev/null || true
                iptables -t nat -D POSTROUTING -d "${old_ip}" -p tcp --dport 7547 -j MASQUERADE 2>/dev/null || true
                iptables -t nat -D POSTROUTING -s "${old_ip}" -o ppp+ -j MASQUERADE 2>/dev/null || true
            fi
        done
        iptables -t nat -C PREROUTING -i ppp+ -d "${GW_IP}" -p tcp --dport 7547 -j DNAT --to-destination "${cwmp_ip}:7547" 2>/dev/null || \
            iptables -t nat -A PREROUTING -i ppp+ -d "${GW_IP}" -p tcp --dport 7547 -j DNAT --to-destination "${cwmp_ip}:7547"
        iptables -t nat -C POSTROUTING -d "${cwmp_ip}" -p tcp --dport 7547 -j MASQUERADE 2>/dev/null || \
            iptables -t nat -A POSTROUTING -d "${cwmp_ip}" -p tcp --dport 7547 -j MASQUERADE
        iptables -t nat -C POSTROUTING -s "${cwmp_ip}" -o ppp+ -j MASQUERADE 2>/dev/null || \
            iptables -t nat -A POSTROUTING -s "${cwmp_ip}" -o ppp+ -j MASQUERADE
    fi
}

sync_accel_runtime
(while true; do sleep 15; sync_accel_runtime; done) </dev/null >/dev/null 2>&1 &

echo "[Accel-PPP] Starting SSTP (${SSTP_PORT}/tcp) + L2TP (${L2TP_PORT}/udp) on ${SUBNET} (GW ${GW_IP}, RADIUS DNAT -> ${RAD_HOST_IP})..."
exec /usr/sbin/accel-pppd -c "${CONF}"
