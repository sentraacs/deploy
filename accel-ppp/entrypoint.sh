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

# Optional CWMP (TCP 7547) over VPN gateway
CWMP_IP="$(getent hosts genieacs-cwmp 2>/dev/null | awk '{print $1; exit}' || true)"
if [[ -n "${CWMP_IP}" ]]; then
    iptables -t nat -C PREROUTING -i ppp+ -d "${GW_IP}" -p tcp --dport 7547 -j DNAT --to-destination "${CWMP_IP}:7547" 2>/dev/null || \
        iptables -t nat -A PREROUTING -i ppp+ -d "${GW_IP}" -p tcp --dport 7547 -j DNAT --to-destination "${CWMP_IP}:7547"
    iptables -t nat -C POSTROUTING -d "${CWMP_IP}" -p tcp --dport 7547 -j MASQUERADE 2>/dev/null || \
        iptables -t nat -A POSTROUTING -d "${CWMP_IP}" -p tcp --dport 7547 -j MASQUERADE
fi

iptables -C FORWARD -i ppp+ -j ACCEPT 2>/dev/null || iptables -A FORWARD -i ppp+ -j ACCEPT
iptables -C FORWARD -o ppp+ -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -o ppp+ -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
iptables -C FORWARD -i eth+ -o ppp+ -d "${SUBNET}" -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -i eth+ -o ppp+ -d "${SUBNET}" -j ACCEPT

echo "[Accel-PPP] Starting SSTP (${SSTP_PORT}/tcp) + L2TP (${L2TP_PORT}/udp) on ${SUBNET} (GW ${GW_IP}, RADIUS DNAT -> ${RAD_HOST_IP})..."
exec /usr/sbin/accel-pppd -c "${CONF}"
