#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export NEEDRESTART_SUSPEND=1

# ==============================================================================
# SentraACS Public Interactive Installer (https://github.com/sentraacs/deploy)
# One-liner:
#   curl -fsSL https://raw.githubusercontent.com/sentraacs/deploy/main/install.sh | sudo bash
# ==============================================================================

DEPLOY_REPO_URL="https://github.com/sentraacs/deploy.git"
DEFAULT_INSTALL_DIR="/opt/sentraacs"

# Auto-bootstrap when executed via `curl ... | bash`
SCRIPT_SRC="${BASH_SOURCE[0]:-}"
LOCAL_DIR=""
if [[ -n "${SCRIPT_SRC}" && -f "${SCRIPT_SRC}" ]]; then
  LOCAL_DIR="$(cd "$(dirname "${SCRIPT_SRC}")" && pwd)"
fi

if [[ -z "${LOCAL_DIR}" || ! -f "${LOCAL_DIR}/docker-compose.yml" ]]; then
  echo "[INFO] Menyiapkan installer SentraACS di ${DEFAULT_INSTALL_DIR}..."
  if ! command -v git >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update -y >/dev/null 2>&1 && apt-get install -y git >/dev/null 2>&1
    else
      echo "[ERROR] Git belum terpasang. Pasang git terlebih dahulu lalu jalankan ulang."
      exit 1
    fi
  fi
  if [[ -d "${DEFAULT_INSTALL_DIR}/.git" ]]; then
    git -C "${DEFAULT_INSTALL_DIR}" pull --ff-only origin main >/dev/null 2>&1 || true
  else
    git clone "${DEPLOY_REPO_URL}" "${DEFAULT_INSTALL_DIR}"
  fi
  if [[ -e /dev/tty ]]; then
    exec bash "${DEFAULT_INSTALL_DIR}/install.sh" < /dev/tty
  else
    exec bash "${DEFAULT_INSTALL_DIR}/install.sh"
  fi
fi

if [[ ! -t 0 && -e /dev/tty ]]; then
  exec < /dev/tty
fi

ROOT_DIR="${LOCAL_DIR}"
ENV_FILE="${ROOT_DIR}/.env"
EXAMPLE_FILE="${ROOT_DIR}/.env.example"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  RED='\033[1;31m'
  GREEN='\033[1;32m'
  YELLOW='\033[1;33m'
  BLUE='\033[1;34m'
  MAGENTA='\033[1;35m'
  CYAN='\033[1;36m'
  WHITE='\033[1;37m'
  DIM='\033[0;37m'
  NC='\033[0m'
else
  RED='' GREEN='' YELLOW='' BLUE='' MAGENTA='' CYAN='' WHITE='' DIM='' NC=''
fi

trap 'tput cnorm 2>/dev/null || true' EXIT

render_step() {
  local step_no="$1"
  local step_title="$2"
  local bar=""
  local idx
  for idx in 1 2 3 4 5; do
    if [[ ${idx} -le ${step_no} ]]; then
      bar="${bar}■"
    else
      bar="${bar}□"
    fi
  done
  clear 2>/dev/null || true
  echo -e "${CYAN}====================================================================${NC}"
  echo -e "${WHITE}  SentraACS Platform Installer ${DIM}(Billing + FreeRADIUS + TR-069)${NC}"
  echo -e "  ${GREEN}[${bar}]${NC} ${CYAN}Langkah ${step_no}/5:${NC} ${WHITE}${step_title}${NC}"
  echo -e "${CYAN}====================================================================${NC}"
  echo ""
}

run_with_spinner() {
  local label="$1"
  shift
  local tmp_log
  tmp_log="$(mktemp)"
  "$@" >"${tmp_log}" 2>&1 &
  local pid=$!
  local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
  local i=0
  tput civis 2>/dev/null || true
  while kill -0 "${pid}" 2>/dev/null; do
    printf "\r  ${CYAN}%s${NC} %s" "${frames[$((i % ${#frames[@]}))]}" "${label}"
    i=$((i + 1))
    sleep 0.1
  done
  local rc=0
  wait "${pid}" || rc=$?
  tput cnorm 2>/dev/null || true
  if [[ ${rc} -eq 0 ]]; then
    printf "\r  ${GREEN}[OK]${NC} %s\n" "${label}"
  else
    printf "\r  ${RED}[GAGAL]${NC} %s\n" "${label}"
    tail -n 30 "${tmp_log}" || true
  fi
  rm -f "${tmp_log}"
  return ${rc}
}

install_docker_auto() {
  local os_id=""
  if [[ -f /etc/os-release ]]; then
    os_id="$(. /etc/os-release && echo "${ID:-}")"
  fi
  if [[ "${os_id}" == "linuxmint" ]]; then
    apt-get update -y
    apt-get install -y docker.io docker-compose-v2 || apt-get install -y docker.io docker-compose-plugin
    return $?
  fi
  if curl -fsSL https://get.docker.com | sh; then
    return 0
  fi
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -y
    apt-get install -y docker.io docker-compose-v2 || apt-get install -y docker.io docker-compose-plugin
    return $?
  fi
  return 1
}

gen_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 24
  else
    head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n'
  fi
}

set_env_val() {
  local key="$1"
  local val="$2"
  if grep -qE "^${key}=" "${ENV_FILE}"; then
    sed -i "s|^${key}=.*|${key}=${val}|" "${ENV_FILE}"
  else
    echo "${key}=${val}" >> "${ENV_FILE}"
  fi
}

detect_lan_ip() {
  local ip
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
  if [[ -z "${ip}" ]]; then
    ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  fi
  echo "${ip:-127.0.0.1}"
}

check_port_free() {
  local port="$1"
  local proto="$2"
  if command -v ss >/dev/null 2>&1; then
    if [[ "${proto}" == "udp" ]]; then
      ! ss -lun | grep -qE ":${port}\b"
    else
      ! ss -ltn | grep -qE ":${port}\b"
    fi
  else
    return 0
  fi
}

clear 2>/dev/null || true
echo -e "${CYAN}====================================================================${NC}"
echo -e "${WHITE}  SentraACS Platform Installer (Billing + FreeRADIUS + GenieACS)${NC}"
echo -e "${CYAN}====================================================================${NC}"
echo ""
echo -e "${YELLOW}[PERSIAPAN SEBELUM MULAI]${NC}"
echo "  Pastikan perangkat Anda sudah memenuhi syarat berikut:"
echo "  1. OS Linux (Ubuntu 22.04/24.04, Debian 12, atau Linux Mint) akses root/sudo."
echo "  2. RAM minimal 1 GB (Mode Ringan Hotspot) atau >= 2 GB (Versi Full)."
echo "  3. Perangkat terhubung internet outbound (untuk download image & update)."
echo "  4. Untuk mode Lokal LAN: disarankan IP LAN sudah statis (DHCP Static Lease)."
echo ""
read -r -p "$(echo -e "${DIM}Tekan [Enter] untuk memeriksa kesiapan sistem...${NC}")" _

# ==============================================================================
# STEP 1/5: PEMERIKSAAN SISTEM & DETEKSI HARDWARE
# ==============================================================================
render_step 1 "PEMERIKSAAN SISTEM & DETEKSI HARDWARE"

OS_NAME="Linux"
if [[ -f /etc/os-release ]]; then
  OS_NAME="$(. /etc/os-release && echo "${PRETTY_NAME:-Linux}")"
fi
RAM_MB="$(awk '/MemTotal/ {printf "%.0f", $2/1024}' /proc/meminfo 2>/dev/null || echo 1024)"
SWAP_MB="$(awk '/SwapTotal/ {printf "%.0f", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)"
CPU_CORES="$(nproc 2>/dev/null || echo 1)"
DISK_FREE_GB="$(df -BG "${ROOT_DIR}" | awk 'NR==2 {gsub(/G/,"",$4); print $4}' || echo 20)"

echo -e "  ${GREEN}[OK]${NC} OS terdeteksi       : ${WHITE}${OS_NAME}${NC}"
echo -e "  ${GREEN}[OK]${NC} CPU & RAM           : ${WHITE}${CPU_CORES} Core | ${RAM_MB} MB RAM | ${SWAP_MB} MB Swap${NC}"
if [[ "${DISK_FREE_GB}" -lt 10 ]]; then
  echo -e "  ${YELLOW}[WARN]${NC} Ruang disk kosong : ${YELLOW}${DISK_FREE_GB} GB${NC} (disarankan minimal 10 GB untuk image Docker)"
else
  echo -e "  ${GREEN}[OK]${NC} Ruang disk kosong   : ${WHITE}${DISK_FREE_GB} GB${NC}"
fi

if ! command -v docker >/dev/null 2>&1; then
  echo -e "  ${YELLOW}[WARN]${NC} Docker belum terpasang."
  read -r -p "  Pasang Docker otomatis sekarang? [Y/n]: " INST_DOCKER
  INST_DOCKER="${INST_DOCKER:-Y}"
  if [[ "${INST_DOCKER,,}" == "y" ]]; then
    if ! run_with_spinner "Mengunduh dan memasang Docker Engine..." install_docker_auto; then
      echo -e "${RED}[ERROR] Gagal memasang Docker otomatis. Cek koneksi/ruang disk atau pasang manual.${NC}"
      exit 1
    fi
    systemctl enable --now docker 2>/dev/null || true
  else
    echo -e "  ${CYAN}[INFO]${NC} Instalasi ditunda karena Docker belum terpasang."
    echo -e "  ${DIM}Silakan pasang Docker terlebih dahulu, lalu jalankan kembali installer.${NC}"
    exit 0
  fi
else
  echo -e "  ${GREEN}[OK]${NC} Docker              : ${WHITE}$(docker --version | cut -d',' -f1)${NC}"
fi

if ! docker compose version >/dev/null 2>&1; then
  echo -e "${RED}[ERROR] Docker Compose v2 plugin tidak ditemukan. Pasang paket docker-compose-plugin.${NC}"
  exit 1
fi

for check_spec in "80:tcp:Dashboard Web" "1812:udp:FreeRADIUS Auth" "1813:udp:FreeRADIUS Acct" "8080:tcp:API Internal"; do
  IFS=':' read -r pnum pproto pdesc <<< "${check_spec}"
  if check_port_free "${pnum}" "${pproto}"; then
    echo -e "  ${GREEN}[OK]${NC} Port ${pnum}/${pproto}        : Kosong (${pdesc})"
  else
    echo -e "  ${YELLOW}[WARN]${NC} Port ${pnum}/${pproto}      : Sudah dipakai proses lain (${pdesc})"
  fi
done

echo ""
RECOMMENDED_TIER="full"
if [[ "${RAM_MB}" -lt 1800 ]]; then
  RECOMMENDED_TIER="lite"
  echo -e "${YELLOW}  [REKOMENDASI HARDWARE — MODE RINGAN (RAM < 2 GB)]${NC}"
  echo -e "  RAM terdeteksi ${WHITE}${RAM_MB} MB${NC}. Agar STB/Mini PC tetap stabil dan tidak hang:"
  echo -e "   ${GREEN}+ Aktif     :${NC} Billing, Voucher Hotspot, Pelanggan, FreeRADIUS, Laporan Keuangan"
  echo -e "   ${RED}- Nonaktif  :${NC} GenieACS TR-069 (MongoDB), WhatsApp Gateway (WAHA), VPN Server"
  if [[ "${SWAP_MB}" -lt 1024 && "${EUID}" -eq 0 && ! -f /swapfile ]]; then
    echo ""
    read -r -p "$(echo -e "${YELLOW}  Buat Swap 2 GB otomatis agar sistem lebih lega? [Y/n]: ${NC}")" MK_SWAP
    MK_SWAP="${MK_SWAP:-Y}"
    if [[ "${MK_SWAP,,}" == "y" ]]; then
      run_with_spinner "Membuat /swapfile 2 GB..." bash -c "fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048; chmod 600 /swapfile; mkswap /swapfile; swapon /swapfile; grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab"
    fi
  fi
else
  echo -e "${GREEN}  [REKOMENDASI HARDWARE — VERSI FULL (RAM >= 2 GB)]${NC}"
  echo -e "  RAM terdeteksi ${WHITE}${RAM_MB} MB${NC}. Perangkat siap menjalankan ${WHITE}Versi Full${NC}"
  echo -e "  (Billing + FreeRADIUS + GenieACS TR-069 + WhatsApp WAHA + VPN)."
fi

echo ""
read -r -p "$(echo -e "${DIM}Tekan [Enter] untuk lanjut ke Langkah 2/5...${NC}")" _

# ==============================================================================
# STEP 2/5: PILIH MODE DEPLOYMENT & PAKET LAYANAN
# ==============================================================================
render_step 2 "PILIH MODE DEPLOYMENT & PAKET LAYANAN"

echo "  1) STB / Mini PC / Server Lokal LAN (Hotspot & Billing Lokal) [Default]"
echo "  2) VPS Public + SSL HTTPS (Butuh Domain Public)"
echo "  3) Server Lokal + Cloudflare Tunnel (Akses Luar tanpa IP Public)"
echo "  4) Server Lokal + WireGuard Relay"
read -r -p "Masukkan pilihan [1-4] (default: 1): " MODE_CHOICE
MODE_CHOICE="${MODE_CHOICE:-1}"

if [[ "${RECOMMENDED_TIER}" == "lite" ]]; then
  echo ""
  echo "Pilih Paket Layanan:"
  echo "  1) Mode Ringan 1 GB (Billing + Voucher Hotspot + FreeRADIUS) [Direkomendasikan]"
  echo "  2) Mode Full (Paksa aktifkan TR-069 + WAHA - berisiko lambat/OOM)"
  read -r -p "Masukkan pilihan [1-2] (default: 1): " TIER_CHOICE
  TIER_CHOICE="${TIER_CHOICE:-1}"
else
  echo ""
  echo "Pilih Paket Layanan:"
  echo "  1) Mode Full (Billing + FreeRADIUS + TR-069 GenieACS + WAHA) [Direkomendasikan]"
  echo "  2) Mode Ringan (Billing + Voucher Hotspot + FreeRADIUS saja)"
  read -r -p "Masukkan pilihan [1-2] (default: 1): " TIER_CHOICE
  TIER_CHOICE="${TIER_CHOICE:-1}"
fi

if [[ ( "${RECOMMENDED_TIER}" == "lite" && "${TIER_CHOICE}" == "1" ) || ( "${RECOMMENDED_TIER}" == "full" && "${TIER_CHOICE}" == "2" ) ]]; then
  INSTALL_TIER="lite"
else
  INSTALL_TIER="full"
fi

if [[ ! -f "${ENV_FILE}" ]]; then
  if [[ ! -f "${EXAMPLE_FILE}" ]]; then
    echo -e "${RED}[ERROR] File ${EXAMPLE_FILE} tidak ditemukan.${NC}"
    exit 1
  fi
  cp "${EXAMPLE_FILE}" "${ENV_FILE}"
  set_env_val "DEFAULT_THEME" "sentra-clean"
  set_env_val "JWT_SECRET" "$(gen_secret)"
  set_env_val "ENCRYPTION_KEY" "$(gen_secret)"
  set_env_val "POSTGRES_PASSWORD" "$(gen_secret | cut -c1-24)"
  set_env_val "RADIUS_DB_PASSWORD" "$(gen_secret | cut -c1-24)"
  set_env_val "GENIEACS_EXT_SECRET" "$(gen_secret | cut -c1-24)"
  set_env_val "WAHA_API_KEY" "$(gen_secret | cut -c1-24)"
  chmod 600 "${ENV_FILE}"
fi

# ==============================================================================
# STEP 3/5: KONFIGURASI IDENTITAS & AKUN SUPERADMIN
# ==============================================================================
render_step 3 "KONFIGURASI IDENTITAS & AKUN SUPERADMIN"

read -r -p "  Nama Usaha / ISP (APP_NAME) [SentraACS]: " IN_APP_NAME
IN_APP_NAME="${IN_APP_NAME:-SentraACS}"
read -r -p "  Timezone (TZ) [Asia/Jakarta]: " IN_TZ
IN_TZ="${IN_TZ:-Asia/Jakarta}"
case "${IN_TZ,,}" in
  asia/jakarta|wib) IN_TZ="Asia/Jakarta" ;;
  asia/makassar|wita) IN_TZ="Asia/Makassar" ;;
  asia/jayapura|wit) IN_TZ="Asia/Jayapura" ;;
esac
read -r -p "  Username Superadmin [admin]: " IN_ADMIN_USER
IN_ADMIN_USER="${IN_ADMIN_USER:-admin}"
read -r -p "  Nama Tampilan Admin [Superadmin]: " IN_ADMIN_NAME
IN_ADMIN_NAME="${IN_ADMIN_NAME:-Superadmin}"
read -r -p "  Email Admin [admin@local.lan]: " IN_ADMIN_EMAIL
IN_ADMIN_EMAIL="${IN_ADMIN_EMAIL:-admin@local.lan}"
while true; do
  read -r -s -p "  Password Admin (min. 8 karakter, kosongkan untuk acak aman): " IN_ADMIN_PASS
  echo ""
  if [[ -z "${IN_ADMIN_PASS}" ]]; then
    IN_ADMIN_PASS="$(gen_secret | cut -c1-14)"
    echo -e "  ${GREEN}[OK]${NC} Password acak dibuat: ${YELLOW}${IN_ADMIN_PASS}${NC}"
    break
  fi
  if [[ ${#IN_ADMIN_PASS} -lt 8 ]]; then
    echo -e "  ${YELLOW}[WARN]${NC} Password terlalu pendek (${#IN_ADMIN_PASS} karakter). Wajib minimal 8 karakter."
    continue
  fi
  if [[ "${IN_ADMIN_PASS}" == "ChangeMe123!" || "${IN_ADMIN_PASS,,}" == "admin123" || "${IN_ADMIN_PASS,,}" == "password" ]]; then
    echo -e "  ${YELLOW}[WARN]${NC} Password terlalu umum. Gunakan kombinasi lain."
    continue
  fi
  break
done

set_env_val "APP_NAME" "${IN_APP_NAME}"
set_env_val "TZ" "${IN_TZ}"
set_env_val "ADMIN_USERNAME" "${IN_ADMIN_USER}"
set_env_val "ADMIN_NAME" "${IN_ADMIN_NAME}"
set_env_val "ADMIN_EMAIL" "${IN_ADMIN_EMAIL}"
set_env_val "ADMIN_PASSWORD" "${IN_ADMIN_PASS}"
set_env_val "INSTALL_TIER" "${INSTALL_TIER}"

# ==============================================================================
# STEP 4/5: KONFIGURASI JARINGAN LOKAL, MIKROTIK RADIUS & FIREWALL
# ==============================================================================
render_step 4 "KONFIGURASI JARINGAN LOKAL, MIKROTIK RADIUS & VPN"

LAN_IP="$(detect_lan_ip)"
case "${MODE_CHOICE}" in
  1)
    DEPLOY_PROFILE="local-lan"
    set_env_val "APP_DOMAIN" ":80"
    set_env_val "RADIUS_BIND_IP" "0.0.0.0"
    echo -e "  IP LAN terdeteksi: ${WHITE}${LAN_IP}${NC}"
    read -r -p "  Gunakan IP LAN ${LAN_IP} untuk panduan setting MikroTik? [Y/n]: " USE_LAN
    USE_LAN="${USE_LAN:-Y}"
    if [[ "${USE_LAN,,}" != "y" ]]; then
      read -r -p "  Masukkan IP LAN server Anda: " LAN_IP
    fi
    ;;
  2)
    DEPLOY_PROFILE="public-vps"
    read -r -p "  Domain aplikasi (mis. panel.ispanda.com atau ':80' via IP): " DOMAIN_VAL
    DOMAIN_VAL="${DOMAIN_VAL:-:80}"
    set_env_val "APP_DOMAIN" "${DOMAIN_VAL}"
    set_env_val "RADIUS_BIND_IP" "0.0.0.0"
    PUB_IP="$(curl -fsS --max-time 4 https://api.ipify.org 2>/dev/null || curl -fsS --max-time 4 https://ifconfig.me 2>/dev/null || true)"
    if [[ -n "${PUB_IP}" ]]; then
      LAN_IP="${PUB_IP}"
      echo -e "  ${GREEN}[OK]${NC} IP Publik terdeteksi: ${WHITE}${LAN_IP}${NC}"
    fi
    ;;
  3)
    DEPLOY_PROFILE="local-lan,local-cloudflare"
    set_env_val "RADIUS_BIND_IP" "0.0.0.0"
    set_env_val "CADDY_ADDRESS" ":80"
    read -r -p "  Domain publik Cloudflare Tunnel (mis. billing.ispanda.com, opsional): " CF_DOMAIN
    CF_DOMAIN="${CF_DOMAIN#https://}"
    CF_DOMAIN="${CF_DOMAIN#http://}"
    CF_DOMAIN="${CF_DOMAIN%/}"
    if [[ -n "${CF_DOMAIN}" ]]; then
      set_env_val "APP_DOMAIN" "${CF_DOMAIN}"
    else
      set_env_val "APP_DOMAIN" ":80"
    fi
    read -r -p "  Masukkan CLOUDFLARE_TUNNEL_TOKEN: " CF_TOKEN
    [[ -n "${CF_TOKEN}" ]] && set_env_val "CLOUDFLARE_TUNNEL_TOKEN" "${CF_TOKEN}"
    ;;
  4)
    DEPLOY_PROFILE="local-relay"
    set_env_val "RADIUS_BIND_IP" "0.0.0.0"
    if [[ ! -f "${ROOT_DIR}/relay/wg0.conf" ]]; then
      echo -e "  ${YELLOW}[WARN]${NC} Letakkan konfigurasi WireGuard di ${ROOT_DIR}/relay/wg0.conf"
    fi
    ;;
  *)
    echo -e "${RED}[ERROR] Pilihan mode tidak valid.${NC}"
    exit 1
    ;;
esac

read -r -p "  RADIUS Secret untuk MikroTik (kosongkan untuk acak aman): " IN_RAD_SEC
if [[ -z "${IN_RAD_SEC}" ]]; then
  IN_RAD_SEC="$(gen_secret | cut -c1-16)"
fi
set_env_val "RADIUS_DEFAULT_SECRET" "${IN_RAD_SEC}"

EXTRA_PROFILES="radius"
if [[ "${INSTALL_TIER}" == "full" ]]; then
  read -r -p "  Aktifkan GenieACS TR-069 (MongoDB + port 7547)? [Y/n]: " EN_TR
  EN_TR="${EN_TR:-Y}"
  if [[ "${EN_TR,,}" == "y" ]]; then
    EXTRA_PROFILES="${EXTRA_PROFILES},tr069"
    read -r -p "  Buka port TR-069 CWMP (7547) ke jaringan LAN/Public? [Y/n]: " OPEN_CWMP
    OPEN_CWMP="${OPEN_CWMP:-Y}"
    if [[ "${OPEN_CWMP,,}" == "y" ]]; then
      set_env_val "GENIEACS_CWMP_BIND_IP" "0.0.0.0"
      set_env_val "GENIEACS_FS_BIND_IP" "0.0.0.0"
    fi
  fi
  read -r -p "  Aktifkan WhatsApp Gateway (WAHA)? [Y/n]: " EN_WA
  EN_WA="${EN_WA:-Y}"
  [[ "${EN_WA,,}" == "y" ]] && EXTRA_PROFILES="${EXTRA_PROFILES},waha"

  modprobe wireguard >/dev/null 2>&1 || true
  modprobe ppp_generic >/dev/null 2>&1 || true
  HAS_WG=0; [[ -d /sys/module/wireguard ]] && HAS_WG=1
  HAS_TUN=0; [[ -e /dev/net/tun ]] && HAS_TUN=1
  HAS_PPP=0; [[ -e /dev/ppp ]] && HAS_PPP=1

  echo ""
  echo -e "  ${CYAN}Pilih Engine VPN untuk koneksi MikroTik -> RADIUS:${NC}"
  echo -e "    1) Tanpa VPN (MikroTik di LAN sama / IP Public) [Default]"
  echo -e "    2) WireGuard (RouterOS v7)          $([[ ${HAS_WG} -eq 1 ]] && echo -e "${GREEN}[Didukung]${NC}" || echo -e "${YELLOW}[Kernel tidak terdeteksi]${NC}")"
  echo -e "    3) OpenVPN (RouterOS v6 & v7)       $([[ ${HAS_TUN} -eq 1 ]] && echo -e "${GREEN}[Didukung]${NC}" || echo -e "${YELLOW}[/dev/net/tun tidak ada]${NC}")"
  echo -e "    4) SSTP / L2TP (Accel-PPP)          $([[ ${HAS_PPP} -eq 1 ]] && echo -e "${GREEN}[Didukung]${NC}" || echo -e "${YELLOW}[/dev/ppp tidak ada]${NC}")"
  echo -e "    5) Semua VPN yang didukung perangkat ini"
  read -r -p "  Pilihan VPN [1-5] (default: 1): " VPN_CHOICE
  VPN_CHOICE="${VPN_CHOICE:-1}"
  case "${VPN_CHOICE}" in
    2) [[ ${HAS_WG} -eq 1 ]] && EXTRA_PROFILES="${EXTRA_PROFILES},vpn-wireguard" || echo -e "  ${YELLOW}[WARN] WireGuard dilewati karena modul kernel tidak tersedia.${NC}" ;;
    3) [[ ${HAS_TUN} -eq 1 ]] && EXTRA_PROFILES="${EXTRA_PROFILES},vpn-openvpn" || echo -e "  ${YELLOW}[WARN] OpenVPN dilewati karena /dev/net/tun tidak tersedia.${NC}" ;;
    4) [[ ${HAS_PPP} -eq 1 ]] && EXTRA_PROFILES="${EXTRA_PROFILES},vpn-accel" || echo -e "  ${YELLOW}[WARN] Accel-PPP dilewati karena /dev/ppp tidak tersedia di VPS ini.${NC}" ;;
    5)
      [[ ${HAS_WG} -eq 1 ]] && EXTRA_PROFILES="${EXTRA_PROFILES},vpn-wireguard"
      [[ ${HAS_TUN} -eq 1 ]] && EXTRA_PROFILES="${EXTRA_PROFILES},vpn-openvpn"
      [[ ${HAS_PPP} -eq 1 ]] && EXTRA_PROFILES="${EXTRA_PROFILES},vpn-accel"
      ;;
    *) ;;
  esac
fi

read -r -p "  Aktifkan TR-069 ONT Simulator uji coba? [y/N]: " ENABLE_SIM
[[ "${ENABLE_SIM,,}" == "y" ]] && EXTRA_PROFILES="${EXTRA_PROFILES},dev-sim"

set_env_val "DEPLOY_PROFILE" "${DEPLOY_PROFILE}"
set_env_val "EXTRA_PROFILES" "${EXTRA_PROFILES}"
set_env_val "DEPLOY_MODE" "${DEPLOY_PROFILE}"
set_env_val "LOCAL_LAN_IP" "${LAN_IP}"

ARCH_NAME="$(uname -m 2>/dev/null || echo x86_64)"
MONGO_IMG="mongo:7"
if [[ "${ARCH_NAME}" == arm* || "${ARCH_NAME}" == aarch64* ]]; then
  MONGO_IMG="mongo:4.4"
elif ! grep -qw 'avx' /proc/cpuinfo 2>/dev/null; then
  MONGO_IMG="mongo:4.4"
fi
set_env_val "MONGO_IMAGE" "${MONGO_IMG}"
if [[ "${EXTRA_PROFILES}" == *"tr069"* && "${MONGO_IMG}" == "mongo:4.4" ]]; then
  echo -e "  ${CYAN}[INFO]${NC} CPU/Arsitektur (${ARCH_NAME}) memakai ${WHITE}mongo:4.4${NC} untuk kompatibilitas STB Armbian / x86 non-AVX."
fi

if [[ "${EUID}" -eq 0 ]] && command -v apt-get >/dev/null 2>&1; then
  if ! command -v snmpd >/dev/null 2>&1; then
    run_with_spinner "Memasang agent SNMP host (snmpd)..." \
      env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq snmpd >/dev/null 2>&1 || true
  fi
  if command -v snmpd >/dev/null 2>&1; then
    mkdir -p /etc/snmp
    cat > /etc/snmp/snmpd.conf <<'SNMPEOF'
agentAddress udp:161
rocommunity sentraacs_ro 127.0.0.1
rocommunity sentraacs_ro 172.16.0.0/12
includeAllDisks 10%
SNMPEOF
    systemctl enable snmpd >/dev/null 2>&1 || true
    systemctl restart snmpd >/dev/null 2>&1 || true
  fi
fi

if command -v ufw >/dev/null 2>&1; then
  if ufw status 2>/dev/null | grep -q "Status: active"; then
    read -r -p "  UFW aktif — buka port SSH, Web, RADIUS, CoA & VPN otomatis? [Y/n]: " OPEN_UFW
  else
    read -r -p "  Aktifkan Firewall UFW & buka port SSH, Web, RADIUS, CoA & VPN otomatis? [Y/n]: " OPEN_UFW
  fi
  OPEN_UFW="${OPEN_UFW:-Y}"
  if [[ "${OPEN_UFW,,}" == "y" ]]; then
    ufw allow 22/tcp >/dev/null 2>&1 || true
    ufw allow 80/tcp >/dev/null 2>&1 || true
    ufw allow 1812/udp >/dev/null 2>&1 || true
    ufw allow 1813/udp >/dev/null 2>&1 || true
    ufw allow 3799/udp >/dev/null 2>&1 || true
    [[ "${DEPLOY_PROFILE}" == "public-vps" ]] && ufw allow 443/tcp >/dev/null 2>&1 || true
    [[ "${EXTRA_PROFILES}" == *"tr069"* ]] && ufw allow 7547/tcp >/dev/null 2>&1 || true
    [[ "${EXTRA_PROFILES}" == *"vpn-openvpn"* ]] && ufw allow 1194/tcp >/dev/null 2>&1 || true
    [[ "${EXTRA_PROFILES}" == *"vpn-accel"* ]] && { ufw allow 8443/tcp >/dev/null 2>&1 || true; ufw allow 1701/udp >/dev/null 2>&1 || true; }
    [[ "${EXTRA_PROFILES}" == *"vpn-wireguard"* ]] && ufw allow 51820/udp >/dev/null 2>&1 || true
    ufw --force enable >/dev/null 2>&1 || true
    echo -e "  ${GREEN}[OK]${NC} Firewall UFW aktif dan seluruh port layanan sudah dibuka."
  fi
fi

# ==============================================================================
# STEP 5/5: RINGKASAN KONFIGURASI & EKSEKUSI
# ==============================================================================
render_step 5 "RINGKASAN KONFIGURASI & INSTALASI"

echo -e "  Mode Deployment  : ${YELLOW}${DEPLOY_PROFILE}${NC} (Tier: ${YELLOW}${INSTALL_TIER}${NC})"
echo -e "  Profil Layanan   : ${WHITE}${EXTRA_PROFILES}${NC}"
echo -e "  Nama Usaha       : ${WHITE}${IN_APP_NAME}${NC}"
echo -e "  URL Dashboard    : ${WHITE}http://${LAN_IP}${NC}"
echo -e "  Superadmin       : ${WHITE}${IN_ADMIN_USER}${NC}"
echo -e "  FreeRADIUS Bind  : ${WHITE}0.0.0.0:1812, 1813 (UDP)${NC}"
echo ""
read -r -p "$(echo -e "${GREEN}Lanjutkan instalasi & jalankan server sekarang? [Y/n]: ${NC}")" CONFIRM_RUN
CONFIRM_RUN="${CONFIRM_RUN:-Y}"
if [[ "${CONFIRM_RUN,,}" != "y" ]]; then
  echo -e "${YELLOW}[BATAL] Konfigurasi .env sudah tersimpan. Jalankan ulang install.sh kapan saja.${NC}"
  exit 0
fi

PROFILE_ARGS=()
IFS=',' read -ra P_LIST <<< "${DEPLOY_PROFILE},${EXTRA_PROFILES}"
for p in "${P_LIST[@]}"; do
  p="$(echo "${p}" | tr -d '[:space:]')"
  [[ -n "${p}" ]] && PROFILE_ARGS+=(--profile "${p}")
done

cd "${ROOT_DIR}"
run_with_spinner "Menarik pre-built image SentraACS..." \
  docker compose --env-file "${ENV_FILE}" "${PROFILE_ARGS[@]}" pull --ignore-buildable
if ! run_with_spinner "Menjalankan container SentraACS..." \
  docker compose --env-file "${ENV_FILE}" "${PROFILE_ARGS[@]}" up -d --build; then
  echo ""
  echo -e "${YELLOW}--- Log terakhir sentraacs-app ---${NC}"
  docker logs --tail 35 sentraacs-app 2>&1 || true
  exit 1
fi

echo -e "  ${CYAN}Menunggu SentraACS API sehat...${NC}"
HEALTH_OK=0
for _ in $(seq 1 36); do
  if curl -fsS http://127.0.0.1:8080/api/v1/health >/dev/null 2>&1 || docker exec sentraacs-app curl -fsS http://127.0.0.1:8080/api/v1/health >/dev/null 2>&1; then
    HEALTH_OK=1
    break
  fi
  sleep 3
done

if [[ ${HEALTH_OK} -eq 1 ]]; then
  echo -e "  ${GREEN}[OK]${NC} SentraACS API aktif dan sehat!"
else
  echo -e "  ${YELLOW}[WARN]${NC} API masih startup. Cek status dengan perintah: sentra"
fi

if [[ "${EUID}" -eq 0 ]]; then
  mkdir -p /etc/sentraacs /etc/systemd/journald.conf.d
  echo "${ROOT_DIR}" > /etc/sentraacs/install.dir
  chmod +x "${ROOT_DIR}/sentra-cli.sh"
  ln -sf "${ROOT_DIR}/sentra-cli.sh" /usr/local/bin/sentra
  printf '[Journal]\nSystemMaxUse=500M\n' > /etc/systemd/journald.conf.d/99-sentraacs.conf
  systemctl restart systemd-journald >/dev/null 2>&1 || true
  if [[ -f "${ROOT_DIR}/install-updater.sh" ]]; then
    SENTRAACS_ROOT="${ROOT_DIR}" bash "${ROOT_DIR}/install-updater.sh" >/dev/null 2>&1 || true
  fi
fi

echo ""
echo -e "${GREEN}====================================================================${NC}"
echo -e "${WHITE}  INSTALASI SELESAI — SIAP PAKAI (TERIMA BERES)${NC}"
echo -e "${GREEN}====================================================================${NC}"
if [[ "${DEPLOY_PROFILE}" == *"local-cloudflare"* ]]; then
  if [[ -n "${CF_DOMAIN:-}" ]]; then
    echo -e "  1. Dashboard & Portal Publik : ${CYAN}https://${CF_DOMAIN}${NC}"
    echo -e "     Akses Lokal (LAN)         : ${CYAN}http://${LAN_IP}${NC}"
  else
    echo -e "  1. Dashboard Admin / Kasir   : ${CYAN}http://${LAN_IP}${NC}"
  fi
  echo -e "     Target Service Cloudflare : ${WHITE}http://sentraacs-app:8080${NC}"
elif [[ "${DEPLOY_PROFILE}" == "public-vps" && -n "${DOMAIN_VAL:-}" && "${DOMAIN_VAL}" != ":80" ]]; then
  echo -e "  1. Dashboard Admin / Kasir : ${CYAN}https://${DOMAIN_VAL}${NC}"
  echo -e "     ${DIM}*(Jika memakai Cloudflare Proxy / awan oranye, wajib set SSL/TLS ke Full (Strict) agar tidak redirect loop)*${NC}"
else
  echo -e "  1. Dashboard Admin / Kasir : ${CYAN}http://${LAN_IP}${NC}"
fi
echo -e "     Username                : ${WHITE}${IN_ADMIN_USER}${NC}"
echo -e "     Password                : ${YELLOW}${IN_ADMIN_PASS}${NC}"
echo ""
echo -e "  2. Panel Kontrol Terminal  : ketik ${CYAN}sentra${NC}"
echo -e "  3. File Konfigurasi        : ${ENV_FILE}"
echo -e "  4. Update / Kelola         : ketik ${CYAN}sentra${NC} lalu pilih menu (4)"
echo -e "${GREEN}====================================================================${NC}"
