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
  local tmp_env="${ENV_FILE}.tmp.$$"
  if [[ ! -f "${ENV_FILE}" ]]; then
    : > "${ENV_FILE}"
  fi
  ENV_KEY="${key}" ENV_VAL="${val}" awk '
    BEGIN { k = ENVIRON["ENV_KEY"]; v = ENVIRON["ENV_VAL"]; found = 0 }
    index($0, k "=") == 1 {
      print k "=" v
      found = 1
      next
    }
    { print }
    END { if (!found) print k "=" v }
  ' "${ENV_FILE}" > "${tmp_env}" && mv -f "${tmp_env}" "${ENV_FILE}"
}

get_env_val() {
  local key="$1"
  local default_val="${2:-}"
  local raw=""
  if [[ -f "${ENV_FILE}" ]]; then
    raw="$(awk -v k="${key}" '
      index($0, k "=") == 1 {
        val = substr($0, length(k) + 2)
      }
      END { print val }
    ' "${ENV_FILE}" | tr -d '\r')"
  fi
  if [[ "${raw}" == \"*\" && "${raw}" == *\" ]]; then
    raw="${raw#\"}"
    raw="${raw%\"}"
  elif [[ "${raw}" == \'*\' && "${raw}" == *\' ]]; then
    raw="${raw#\'}"
    raw="${raw%\'}"
  fi
  if [[ -n "${raw}" ]]; then
    printf '%s' "${raw}"
  else
    printf '%s' "${default_val}"
  fi
}

# Reconcile Postgres role passwords with .env so re-installs reusing an existing pg_data volume do not fail with SQLSTATE 28P01.
reconcile_postgres_passwords() {
  local pg_user pg_db pg_pass rad_user rad_pass
  pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
  pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
  pg_pass="$(get_env_val "POSTGRES_PASSWORD" "")"
  rad_user="$(get_env_val "RADIUS_DB_USER" "freeradius")"
  rad_pass="$(get_env_val "RADIUS_DB_PASSWORD" "")"

  if [[ -z "${pg_pass}" && -z "${rad_pass}" ]]; then
    return 0
  fi

  # Wait on 127.0.0.1 TCP so first-boot initdb (Unix-socket-only temporary server) has finished.
  local ready=0
  for _ in $(seq 1 30); do
    if docker exec sentraacs-postgres pg_isready -h 127.0.0.1 -U "${pg_user}" -d "${pg_db}" >/dev/null 2>&1 \
      || docker exec sentraacs-postgres pg_isready -h 127.0.0.1 >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 2
  done

  if [[ ${ready} -ne 1 ]]; then
    echo "[WARN] PostgreSQL belum siap dalam 60 detik; melewati sinkronisasi password otomatis."
    return 0
  fi

  local sql_user="${pg_user}"
  if ! docker exec sentraacs-postgres psql -U "${sql_user}" -d postgres -tAc "SELECT 1" >/dev/null 2>&1; then
    if docker exec sentraacs-postgres psql -U postgres -d postgres -tAc "SELECT 1" >/dev/null 2>&1; then
      sql_user="postgres"
    else
      echo "[WARN] Tidak dapat mengakses socket lokal PostgreSQL untuk sinkronisasi password."
      return 0
    fi
  fi

  if docker exec -i sentraacs-postgres psql -v ON_ERROR_STOP=1 -q \
    -U "${sql_user}" -d postgres \
    -v pg_user="${pg_user}" \
    -v pg_pass="${pg_pass}" \
    -v rad_user="${rad_user}" \
    -v rad_pass="${rad_pass}" >/dev/null <<'EOSQL'
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L;', rolname, :'pg_pass')
FROM pg_roles
WHERE rolname = :'pg_user' AND :'pg_pass' <> ''
\gexec
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L;', rolname, :'rad_pass')
FROM pg_roles
WHERE rolname = :'rad_user' AND :'rad_pass' <> ''
\gexec
EOSQL
  then
    echo "[OK] Kredensial database PostgreSQL disinkronkan dengan .env."
  else
    echo "[WARN] Gagal menyinkronkan password PostgreSQL secara otomatis."
  fi
}

start_and_reconcile_postgres() {
  docker compose "${COMPOSE_FILES[@]}" --env-file "${ENV_FILE}" up -d postgres
  reconcile_postgres_passwords
}

derive_root_domain() {
  local raw="${1:-}"
  raw="${raw#https://}"
  raw="${raw#http://}"
  raw="${raw%%/*}"
  raw="${raw%%:*}"
  raw="${raw,,}"
  raw="${raw#www.}"
  if [[ -z "${raw}" || "${raw}" == "localhost" || "${raw}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    echo ""
    return
  fi
  local IFS='.'
  read -ra parts <<< "${raw}"
  local n=${#parts[@]}
  if [[ ${n} -lt 2 ]]; then
    echo ""
    return
  fi
  local min_root=2
  if [[ ${n} -ge 3 ]]; then
    local tail2="${parts[$((n-2))]}.${parts[$((n-1))]}"
    case "${tail2}" in
      co.id|my.id|or.id|web.id|net.id|ac.id|sch.id|go.id|biz.id|ponpes.id|com.sg|com.my|co.uk|com.au)
        min_root=3
        ;;
    esac
  fi
  if [[ ${n} -gt ${min_root} ]]; then
    case "${parts[0]}" in
      erp|billing|panel|app|acs|admin|dashboard|portal|noc|bss|isp|manage|crm|my|srv)
        echo "${parts[*]:1}"
        return
        ;;
    esac
  fi
  echo "${raw}"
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
echo -e "${WHITE}  SentraACS Platform Installer (Billing + FreeRADIUS + RustACS)${NC}"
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

ARCH_NAME="$(uname -m 2>/dev/null || echo x86_64)"
case "${ARCH_NAME}" in
  aarch64|arm64|armv7l|armhf) ARCH_LABEL="ARM (${ARCH_NAME})" ;;
  *) ARCH_LABEL="${ARCH_NAME}" ;;
esac
LAN_IP="$(detect_lan_ip)"
PUB_IP="$(curl -fsS --max-time 4 https://api.ipify.org 2>/dev/null || curl -fsS --max-time 4 https://ifconfig.me 2>/dev/null || true)"
VIRT_TYPE="$(systemd-detect-virt 2>/dev/null || echo none)"

is_private_ipv4() {
  local ip="${1:-}"
  [[ "${ip}" =~ ^10\. ]] || [[ "${ip}" =~ ^192\.168\. ]] || [[ "${ip}" =~ ^172\.(1[6-9]|2[0-9]|3[0-1])\. ]] || [[ "${ip}" =~ ^100\.(6[4-9]|[7-9][0-9]|1[0-1][0-9]|12[0-7])\. ]]
}

if [[ "${ARCH_NAME}" == aarch64 || "${ARCH_NAME}" == arm* || "${VIRT_TYPE}" == "none" ]]; then
  ENV_KIND="LOCAL"
  ENV_LABEL="Perangkat Lokal (${ARCH_LABEL}, LAN ${LAN_IP})"
  RECOMMENDED_MODE="1"
  MODE_HINT="Perangkat lokal. Pilih Mode Lokal LAN (1) atau Cloudflare Tunnel (3) untuk akses luar."
elif [[ -n "${PUB_IP}" && "${PUB_IP}" == "${LAN_IP}" ]] && ! is_private_ipv4 "${LAN_IP}"; then
  ENV_KIND="VPS_DEDICATED"
  ENV_LABEL="VPS IP Dedicated (${PUB_IP}, ${VIRT_TYPE})"
  RECOMMENDED_MODE="2"
  MODE_HINT="Disarankan Mode 2 (VPS IP Dedicated + Domain HTTPS)."
else
  DMI_VENDOR="$(cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null | tr '\n' ' ' || true)"
  if [[ -f /run/cloud-init/instance-data.json ]] || echo "${DMI_VENDOR}" | grep -qiE 'google|amazon|aws|alibaba|tencent|digitalocean|vultr|linode|hetzner|oracle|microsoft'; then
    ENV_KIND="VPS_CLOUD_VPC"
    ENV_LABEL="Cloud VPS / 1:1 NAT (VPC ${LAN_IP} / Publik ${PUB_IP:-tidak terdeteksi}, ${VIRT_TYPE})"
  else
    ENV_KIND="VPS_NAT_OR_VPC"
    ENV_LABEL="VPS Private + Publik (LAN ${LAN_IP} / Publik ${PUB_IP:-tidak terdeteksi}, ${VIRT_TYPE})"
  fi
  RECOMMENDED_MODE="2"
  MODE_HINT="Pilih Mode 2 jika IP Publik dedicated (AWS/GCP/Alibaba/Tencent, buka port di Security Group). Pilih Mode 3 (Cloudflare Tunnel) jika VPS NAT terbatas."
fi

echo -e "  ${GREEN}[OK]${NC} OS & Arsitektur     : ${WHITE}${OS_NAME} (${ARCH_LABEL})${NC}"
echo -e "  ${GREEN}[OK]${NC} CPU & RAM           : ${WHITE}${CPU_CORES} Core | ${RAM_MB} MB RAM | ${SWAP_MB} MB Swap${NC}"
echo -e "  ${GREEN}[OK]${NC} Lingkungan Jaringan : ${WHITE}${ENV_LABEL}${NC}"
echo -e "  ${CYAN}       Rekomendasi      :${NC} ${MODE_HINT}"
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
  echo -e "   ${RED}- Nonaktif  :${NC} RustACS TR-069, WhatsApp Gateway (WAHA), VPN Server"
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
  echo -e "  (Billing + FreeRADIUS + RustACS TR-069 + WhatsApp WAHA + VPN)."
fi

echo ""
read -r -p "$(echo -e "${DIM}Tekan [Enter] untuk lanjut ke Langkah 2/5...${NC}")" _

# ==============================================================================
# STEP 2/5: PILIH MODE DEPLOYMENT & PAKET LAYANAN
# ==============================================================================
render_step 2 "PILIH MODE DEPLOYMENT & PAKET LAYANAN"

M1_TAG=""; M2_TAG=""; M3_TAG=""
[[ "${RECOMMENDED_MODE}" == "1" ]] && M1_TAG=" [Direkomendasikan]"
[[ "${RECOMMENDED_MODE}" == "2" ]] && M2_TAG=" [Direkomendasikan]"
[[ "${RECOMMENDED_MODE}" == "3" ]] && M3_TAG=" [Direkomendasikan]"

echo "  1) Perangkat Lokal LAN (Khusus STB / Mini PC / VM Lokal, BUKAN VPS Cloud)${M1_TAG}"
echo "  2) VPS IP Dedicated + Domain HTTPS (Termasuk AWS/GCP/Alibaba/Tencent 1:1 NAT)${M2_TAG}"
echo "  3) Cloudflare Tunnel (Perangkat Lokal atau VPS NAT dengan jatah port terbatas)${M3_TAG}"
echo "  4) Perangkat Lokal + WireGuard Relay"
read -r -p "Masukkan pilihan [1-4] (default: ${RECOMMENDED_MODE}): " MODE_CHOICE
MODE_CHOICE="${MODE_CHOICE:-${RECOMMENDED_MODE}}"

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
  echo "  1) Mode Full (Billing + FreeRADIUS + TR-069 RustACS + WAHA) [Direkomendasikan]"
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
  set_env_val "GENIEACS_NBI_URL" "http://rustacs:7557"
  set_env_val "SENTRA_CWMP_USERNAME" "sentra_cwmp"
  set_env_val "SENTRA_CWMP_PASSWORD" "$(gen_secret | cut -c1-24)"
  set_env_val "NBI_GATEWAY_PUBLIC_PORT" "8758"
  set_env_val "GENIEACS_NBI_GATEWAY_PORT" "8978"
  set_env_val "WAHA_API_KEY" "$(gen_secret | cut -c1-24)"
  chmod 600 "${ENV_FILE}"
fi

# ==============================================================================
# STEP 3/5: KREDENSIAL SUPERADMIN OTOMATIS
# ==============================================================================
render_step 3 "KREDENSIAL SUPERADMIN OTOMATIS"

IN_APP_NAME="SentraACS"
IN_TZ="Asia/Jakarta"
IN_ADMIN_USER="admin"
IN_ADMIN_NAME="Superadmin"
IN_ADMIN_EMAIL="admin@sentraacs.local"
IN_ADMIN_PASS="$(gen_secret | cut -c1-14)"

echo -e "  ${GREEN}[OK]${NC} Akun Superadmin dibuat otomatis (username: ${WHITE}${IN_ADMIN_USER}${NC})."
echo -e "  ${DIM}Password acak akan ditampilkan di akhir instalasi (bisa direset lewat: sentra -> menu 5).${NC}"

set_env_val "APP_NAME" "${IN_APP_NAME}"
set_env_val "TZ" "${IN_TZ}"
set_env_val "ADMIN_USERNAME" "${IN_ADMIN_USER}"
set_env_val "ADMIN_NAME" "${IN_ADMIN_NAME}"
set_env_val "ADMIN_EMAIL" "${IN_ADMIN_EMAIL}"
set_env_val "ADMIN_PASSWORD" "${IN_ADMIN_PASS}"
set_env_val "INSTALL_TIER" "${INSTALL_TIER}"

# ==============================================================================
# STEP 4/5: KONFIGURASI JARINGAN & LAYANAN
# ==============================================================================
render_step 4 "KONFIGURASI JARINGAN & LAYANAN"

case "${MODE_CHOICE}" in
  1)
    DEPLOY_PROFILE="local-lan"
    set_env_val "APP_DOMAIN" ":80"
    set_env_val "RADIUS_BIND_IP" "0.0.0.0"
    read -r -p "  IP LAN server untuk akses lokal & RADIUS [${LAN_IP}]: " IN_LAN_IP
    LAN_IP="${IN_LAN_IP:-${LAN_IP}}"
    ;;
  2)
    DEPLOY_PROFILE="public-vps"
    read -r -p "  Domain aplikasi (disarankan domain Cloudflare DNS, atau ':80' via IP): " DOMAIN_VAL
    DOMAIN_VAL="${DOMAIN_VAL:-:80}"
    DOMAIN_VAL="${DOMAIN_VAL#https://}"
    DOMAIN_VAL="${DOMAIN_VAL#http://}"
    DOMAIN_VAL="${DOMAIN_VAL%/}"
    set_env_val "APP_DOMAIN" "${DOMAIN_VAL}"
    set_env_val "CADDY_ADDRESS" ""
    set_env_val "RADIUS_BIND_IP" "0.0.0.0"
    ROOT_DOM="$(derive_root_domain "${DOMAIN_VAL}")"
    if [[ -n "${ROOT_DOM}" ]]; then
      set_env_val "NBI_DOMAIN" "nbi.${ROOT_DOM}"
      set_env_val "REMOTE_PROXY_DOMAIN" "${ROOT_DOM}"
      echo -e "  ${GREEN}[OK]${NC} Subdomain NBI (nbi.${ROOT_DOM}) & Remote ONT (*.${ROOT_DOM}) disiapkan untuk 1 Wildcard DNS di Web UI."
    fi
    if [[ -n "${PUB_IP}" ]]; then
      LAN_IP="${PUB_IP}"
      set_env_val "VPS_PUBLIC_IP" "${PUB_IP}"
      echo -e "  ${GREEN}[OK]${NC} IP Publik terdeteksi: ${WHITE}${LAN_IP}${NC}"
    fi
    ;;
  3)
    DEPLOY_PROFILE="local-lan,local-cloudflare"
    set_env_val "RADIUS_BIND_IP" "0.0.0.0"
    set_env_val "CADDY_ADDRESS" ":80"
    read -r -p "  IP LAN server untuk akses lokal, RADIUS & TR-069 [${LAN_IP}]: " IN_LAN_IP
    LAN_IP="${IN_LAN_IP:-${LAN_IP}}"
    echo -e "  ${GREEN}[OK]${NC} RADIUS & CWMP LAN aktif di IP ${WHITE}${LAN_IP}${NC}."
    read -r -p "  Domain publik Cloudflare Tunnel (mis. billing.ispanda.com, opsional): " CF_DOMAIN
    CF_DOMAIN="${CF_DOMAIN#https://}"
    CF_DOMAIN="${CF_DOMAIN#http://}"
    CF_DOMAIN="${CF_DOMAIN%/}"
    if [[ -n "${CF_DOMAIN}" ]]; then
      set_env_val "APP_DOMAIN" "${CF_DOMAIN}"
      ROOT_DOM="$(derive_root_domain "${CF_DOMAIN}")"
      if [[ -n "${ROOT_DOM}" ]]; then
        set_env_val "NBI_DOMAIN" "nbi.${ROOT_DOM}"
        set_env_val "REMOTE_PROXY_DOMAIN" "${ROOT_DOM}"
        echo -e "  ${GREEN}[OK]${NC} Subdomain NBI (nbi.${ROOT_DOM}) & Remote ONT (*.${ROOT_DOM}) disiapkan untuk Cloudflare Tunnel."
      fi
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

IN_RAD_SEC="$(gen_secret | cut -c1-16)"
set_env_val "RADIUS_DEFAULT_SECRET" "${IN_RAD_SEC}"

EXTRA_PROFILES="radius"
if [[ "${INSTALL_TIER}" == "full" ]]; then
  EXTRA_PROFILES="radius,tr069,waha"
  echo -e "  ${GREEN}[OK]${NC} Paket Full aktif otomatis: FreeRADIUS + RustACS TR-069 + WhatsApp WAHA."
fi

set_env_val "DEPLOY_PROFILE" "${DEPLOY_PROFILE}"
set_env_val "EXTRA_PROFILES" "${EXTRA_PROFILES}"
set_env_val "DEPLOY_MODE" "${DEPLOY_PROFILE}"
set_env_val "LOCAL_LAN_IP" "${LAN_IP}"
set_env_val "GENIEACS_NBI_URL" "http://rustacs:7557"
set_env_val "NBI_GATEWAY_PUBLIC_PORT" "8758"
set_env_val "GENIEACS_NBI_GATEWAY_PORT" "8978"
if ! grep -qE "^SENTRA_CWMP_PASSWORD=" "${ENV_FILE}" || grep -qE "^SENTRA_CWMP_PASSWORD=(change_me_cwmp_password)?$" "${ENV_FILE}"; then
  set_env_val "SENTRA_CWMP_USERNAME" "sentra_cwmp"
  set_env_val "SENTRA_CWMP_PASSWORD" "$(gen_secret | cut -c1-24)"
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
    # Auto-detect custom SSH ports (sshd config & active session) so custom SSH is never locked out.
    while read -r ssh_port; do
      if [[ "${ssh_port}" =~ ^[0-9]+$ ]] && (( ssh_port >= 1 && ssh_port <= 65535 )); then
        ufw allow "${ssh_port}/tcp" >/dev/null 2>&1 || true
      fi
    done < <(
      {
        sshd -T 2>/dev/null | awk '$1 == "port" { print $2 }'
        if [[ -n "${SSH_CONNECTION:-}" ]]; then
          echo "${SSH_CONNECTION}" | awk '{ print $4 }'
        fi
      } | sort -u
    )
    ufw allow 80/tcp >/dev/null 2>&1 || true
    ufw allow from 172.16.0.0/12 to any port 161 proto udp >/dev/null 2>&1 || true
    ufw allow 1812/udp >/dev/null 2>&1 || true
    ufw allow 1813/udp >/dev/null 2>&1 || true
    ufw allow 3799/udp >/dev/null 2>&1 || true
    [[ "${DEPLOY_PROFILE}" == "public-vps" ]] && {
      ufw allow 443/tcp >/dev/null 2>&1 || true
      ufw allow 443/udp >/dev/null 2>&1 || true
      ufw allow 8758/tcp >/dev/null 2>&1 || true
      ufw allow 8443/tcp >/dev/null 2>&1 || true
      ufw allow 1701/udp >/dev/null 2>&1 || true
      ufw allow 51820/udp >/dev/null 2>&1 || true
      ufw allow 1194/tcp >/dev/null 2>&1 || true
    }
    if [[ ",${DEPLOY_PROFILE}," == *",local-lan,"* ]]; then
      [[ ",${EXTRA_PROFILES}," == *",tr069,"* ]] && ufw allow 7547/tcp >/dev/null 2>&1 || true
      [[ "${DEPLOY_PROFILE}" == "local-lan" ]] && ufw allow 18900:18909/tcp >/dev/null 2>&1 || true
    fi
    ufw --force enable >/dev/null 2>&1 || true
    echo -e "  ${GREEN}[OK]${NC} Firewall UFW aktif dan seluruh port layanan sudah dibuka."
  fi
fi

# Ensure PPP kernel modules required by Accel-PPP SSTP/L2TP are loaded and persistent across reboots.
if command -v modprobe >/dev/null 2>&1; then
  modprobe ppp_generic >/dev/null 2>&1 || true
  modprobe ppp_async >/dev/null 2>&1 || true
  mkdir -p /etc/modules-load.d
  printf 'ppp_generic\nppp_async\n' > /etc/modules-load.d/sentraacs-ppp.conf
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

configure_docker_address_pools() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || return 0
  command -v docker >/dev/null 2>&1 || return 0
  local daemon_json="/etc/docker/daemon.json"
  local changed="0"
  mkdir -p /etc/docker

  if command -v python3 >/dev/null 2>&1; then
    changed="$(python3 - "${daemon_json}" <<'PY'
import json, os, sys
p = sys.argv[1]
data = {}
if os.path.exists(p):
    try:
        with open(p, "r", encoding="utf-8") as f:
            loaded = json.load(f)
        if isinstance(loaded, dict):
            data = loaded
        else:
            print("0")
            sys.exit(0)
    except Exception:
        print("0")
        sys.exit(0)
if "default-address-pools" in data:
    print("0")
    sys.exit(0)
data["default-address-pools"] = [{"base": "172.29.24.0/21", "size": 24}]
tmp = p + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, p)
print("1")
PY
)" || changed="0"
  elif [[ ! -f "${daemon_json}" ]]; then
    cat > "${daemon_json}" <<'JSON'
{
  "default-address-pools": [
    {
      "base": "172.29.24.0/21",
      "size": 24
    }
  ]
}
JSON
    changed="1"
  fi

  if [[ "${changed}" == "1" ]]; then
    echo -e "  ${GREEN}[OK]${NC} Docker default-address-pools disetel ke 172.29.24.0/21 (size /24)."
    local running_count
    running_count="$(docker ps -q 2>/dev/null | wc -l | tr -d '[:space:]')"
    if [[ "${running_count:-0}" == "0" ]] && command -v systemctl >/dev/null 2>&1; then
      systemctl restart docker >/dev/null 2>&1 || true
    fi
  fi
}

COMPOSE_FILES=(-f "${ROOT_DIR}/docker-compose.yml")
if [[ ",${DEPLOY_PROFILE}," == *",local-lan,"* && -f "${ROOT_DIR}/docker-compose.lan-cwmp.yml" ]]; then
  COMPOSE_FILES+=(-f "${ROOT_DIR}/docker-compose.lan-cwmp.yml")
fi
if [[ -f "${ROOT_DIR}/docker-compose.override.yml" ]]; then
  COMPOSE_FILES+=(-f "${ROOT_DIR}/docker-compose.override.yml")
fi

configure_docker_address_pools

if [[ -f "${ROOT_DIR}/auto-tune.sh" ]]; then
  chmod +x "${ROOT_DIR}/auto-tune.sh"
  bash "${ROOT_DIR}/auto-tune.sh" --env-file "${ENV_FILE}" || true
fi

mkdir -p "${ROOT_DIR}/caddy-sites" "${ROOT_DIR}/updater"
cd "${ROOT_DIR}"
run_with_spinner "Menarik pre-built image SentraACS..." \
  docker compose "${COMPOSE_FILES[@]}" --env-file "${ENV_FILE}" "${PROFILE_ARGS[@]}" pull --ignore-buildable
run_with_spinner "Menyiapkan database PostgreSQL & menyinkronkan kredensial..." \
  start_and_reconcile_postgres
if ! run_with_spinner "Menjalankan container SentraACS..." \
  docker compose "${COMPOSE_FILES[@]}" --env-file "${ENV_FILE}" "${PROFILE_ARGS[@]}" up -d --build; then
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

if [[ ${HEALTH_OK} -eq 1 ]]; then
  clear 2>/dev/null || true
fi
echo -e "${GREEN}====================================================================${NC}"
echo -e "${WHITE}  INSTALASI SELESAI - SIAP PAKAI (TERIMA BERES)${NC}"
echo -e "${GREEN}====================================================================${NC}"
if [[ "${DEPLOY_PROFILE}" == *"local-cloudflare"* ]]; then
  if [[ -n "${CF_DOMAIN:-}" ]]; then
    echo -e "  1. Dashboard & Portal Publik : ${CYAN}https://${CF_DOMAIN}${NC}"
    echo -e "     Akses Lokal (LAN)         : ${CYAN}http://${LAN_IP}${NC}"
  else
    echo -e "  1. Dashboard Admin / Kasir   : ${CYAN}http://${LAN_IP}${NC}"
  fi
  echo -e "     Target Service Cloudflare : ${WHITE}http://sentraacs-app:8080${NC}"
  if [[ ",${EXTRA_PROFILES}," == *",tr069,"* ]]; then
    echo -e "     RustACS CWMP (ONT LAN)    : ${WHITE}http://${LAN_IP}:7547${NC}"
  fi
elif [[ "${DEPLOY_PROFILE}" == "public-vps" && -n "${DOMAIN_VAL:-}" && "${DOMAIN_VAL}" != ":80" ]]; then
  echo -e "  1. Dashboard Admin / Kasir : ${CYAN}https://${DOMAIN_VAL}${NC}"
  echo -e "     ${DIM}*(Jika memakai Cloudflare Proxy / awan oranye, wajib set SSL/TLS ke Full (Strict) agar tidak redirect loop)*${NC}"
else
  echo -e "  1. Dashboard Admin / Kasir : ${CYAN}http://${LAN_IP}${NC}"
  if [[ ",${EXTRA_PROFILES}," == *",tr069,"* ]]; then
    echo -e "     RustACS CWMP (ONT LAN)    : ${WHITE}http://${LAN_IP}:7547${NC}"
    echo -e "     Remote Web UI ONT (LAN)   : ${WHITE}Port 18900-18909/tcp${NC} ${DIM}(otomatis via tombol Remote di Web)${NC}"
  fi
fi
echo -e "     Username                : ${WHITE}${IN_ADMIN_USER}${NC}"
echo -e "     Password                : ${YELLOW}${IN_ADMIN_PASS}${NC}"
echo -e "     ${DIM}Simpan kredensial ini. Jika lupa, reset password via: sudo sentra -> menu (5)${NC}"
echo ""
echo -e "  2. Config NBI, Remote ONT & MikroTik : kelola langsung dari menu Web Dashboard"
echo -e "     ${DIM}(Pengaturan Sistem -> Server & Backup -> ACS Engine untuk aktifkan NBI & 1 Wildcard * Remote ONT)${NC}"
echo -e "     ${DIM}(VPN Server & toggle WAHA/TR-069 dapat diatur lewat 'sudo sentra' -> menu 8)${NC}"
if [[ "${DEPLOY_PROFILE}" == "public-vps" ]]; then
  echo -e "  ${YELLOW}   *Catatan Cloud Firewall : pastikan port 80,443/tcp, 1812,1813,3799/udp (opsional 8758/tcp untuk NBI Gateway HTTPS) dibuka di Security Group (AWS/GCP/Tencent/Alibaba).${NC}"
fi
echo -e "  3. Panel Kontrol Terminal  : ketik ${CYAN}sentra${NC}"
echo -e "  4. File Konfigurasi        : ${ENV_FILE}"
echo -e "  5. Update / Kelola         : ketik ${CYAN}sentra${NC} lalu pilih menu (4)"
echo -e "${GREEN}====================================================================${NC}"
