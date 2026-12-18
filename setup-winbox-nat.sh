#!/usr/bin/env bash
set -euo pipefail

# Idempotent host kernel DST-NAT (PREROUTING + DOCKER-USER) for SentraACS Remote Winbox
# Forwards TCP WINBOX_PORT_START..WINBOX_PORT_END from host public interfaces directly
# into sentraacs-app (172.29.20.4 on sentra_vpn_net) with zero docker-proxy memory overhead.

PORT_START="${WINBOX_PORT_START:-3000}"
PORT_END="${WINBOX_PORT_END:-3254}"
APP_VPN_IP="${APP_VPN_NET_IP:-172.29.20.4}"

if [[ "${PORT_START}" -lt 1024 || "${PORT_END}" -gt 65535 || "${PORT_END}" -lt "${PORT_START}" ]]; then
    echo "[WINBOX-NAT] Invalid port range: ${PORT_START}-${PORT_END}" >&2
    exit 1
fi

PORT_RANGE="${PORT_START}:${PORT_END}"

# Ensure DOCKER-USER chain exists (created by Docker daemon)
iptables -nL DOCKER-USER >/dev/null 2>&1 || iptables -N DOCKER-USER

# 1. Host PREROUTING DNAT for incoming traffic targeting local host IPs -> sentraacs-app
if ! iptables -t nat -C PREROUTING -m addrtype --dst-type LOCAL ! -s "${APP_VPN_IP}" -p tcp --dport "${PORT_RANGE}" -j DNAT --to-destination "${APP_VPN_IP}" 2>/dev/null; then
    iptables -t nat -I PREROUTING 1 -m addrtype --dst-type LOCAL ! -s "${APP_VPN_IP}" -p tcp --dport "${PORT_RANGE}" -j DNAT --to-destination "${APP_VPN_IP}"
    echo "[WINBOX-NAT] Added PREROUTING DNAT tcp/${PORT_RANGE} -> ${APP_VPN_IP}"
else
    echo "[WINBOX-NAT] PREROUTING DNAT tcp/${PORT_RANGE} -> ${APP_VPN_IP} already present"
fi

# 2. Allow forwarded Winbox packets through DOCKER-USER to sentraacs-app & return established flows
if ! iptables -C DOCKER-USER -d "${APP_VPN_IP}" -p tcp --dport "${PORT_RANGE}" -j ACCEPT 2>/dev/null; then
    iptables -I DOCKER-USER 1 -d "${APP_VPN_IP}" -p tcp --dport "${PORT_RANGE}" -j ACCEPT
    echo "[WINBOX-NAT] Added DOCKER-USER ACCEPT ingress -> ${APP_VPN_IP}:${PORT_RANGE}"
fi

if ! iptables -C DOCKER-USER -s "${APP_VPN_IP}" -p tcp --sport "${PORT_RANGE}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null; then
    iptables -I DOCKER-USER 2 -s "${APP_VPN_IP}" -p tcp --sport "${PORT_RANGE}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    echo "[WINBOX-NAT] Added DOCKER-USER ACCEPT return <- ${APP_VPN_IP}:${PORT_RANGE}"
fi

echo "[WINBOX-NAT] Kernel DST-NAT active for tcp/${PORT_START}-${PORT_END} -> ${APP_VPN_IP}"
