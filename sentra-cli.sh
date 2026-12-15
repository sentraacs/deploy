#!/usr/bin/env bash
set -uo pipefail

# ==============================================================================
# SentraACS Control Panel CLI (command: sentra)
# Interactive terminal management for SentraACS
# ==============================================================================

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E "$0" "$@"
  fi
  echo "[ERROR] Jalankan perintah 'sentra' sebagai root atau gunakan 'sudo sentra'." >&2
  exit 1
fi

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

resolve_root_dir() {
  if [[ -n "${SENTRAACS_HOME:-}" && -f "${SENTRAACS_HOME}/docker-compose.yml" ]]; then
    echo "${SENTRAACS_HOME}"
    return
  fi
  if [[ -f "/etc/sentraacs/install.dir" ]]; then
    local saved
    saved="$(tr -d '[:space:]' < /etc/sentraacs/install.dir)"
    if [[ -n "${saved}" && -f "${saved}/docker-compose.yml" ]]; then
      echo "${saved}"
      return
    fi
  fi
  local script_path
  script_path="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
  local candidate
  candidate="$(cd "$(dirname "${script_path}")" && pwd)"
  if [[ -f "${candidate}/docker-compose.yml" ]]; then
    echo "${candidate}"
    return
  fi
  if [[ -f "/opt/sentraacs/docker-compose.yml" ]]; then
    echo "/opt/sentraacs"
    return
  fi
  echo ""
}

ROOT_DIR="$(resolve_root_dir)"
if [[ -z "${ROOT_DIR}" ]]; then
  echo -e "${RED}[ERROR] Direktori instalasi SentraACS tidak ditemukan.${NC}"
  echo -e "${DIM}Jalankan perintah ini dari folder deploy atau set SENTRAACS_HOME=/opt/sentraacs.${NC}"
  exit 1
fi

COMPOSE_FILE="${ROOT_DIR}/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"

trap 'tput cnorm 2>/dev/null || true' EXIT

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
    echo -e "${DIM}--- Detail Output ---${NC}"
    tail -n 25 "${tmp_log}" || true
  fi
  rm -f "${tmp_log}"
  return ${rc}
}

get_env_val() {
  local key="$1"
  local default="${2:-}"
  if [[ -f "${ENV_FILE}" ]]; then
    local val
    val="$(grep -E "^${key}=" "${ENV_FILE}" | tail -n 1 | cut -d'=' -f2- || true)"
    if [[ -n "${val}" ]]; then
      echo "${val}"
      return
    fi
  fi
  echo "${default}"
}

set_env_val() {
  local key="$1"
  local val="$2"
  if [[ ! -f "${ENV_FILE}" ]]; then
    touch "${ENV_FILE}"
  fi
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

gen_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 16
  else
    head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'
  fi
}

build_profile_args() {
  local deploy_mode extra_profiles
  deploy_mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  extra_profiles="$(get_env_val "EXTRA_PROFILES" "radius")"
  local args=(--profile "${deploy_mode}")
  IFS=',' read -ra list <<< "${extra_profiles}"
  for p in "${list[@]}"; do
    p="$(echo "${p}" | tr -d '[:space:]')"
    if [[ -n "${p}" ]]; then
      args+=(--profile "${p}")
    fi
  done
  echo "${args[*]}"
}

dc_cmd() {
  local prof_str
  prof_str="$(build_profile_args)"
  # shellcheck disable=SC2086
  docker compose -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" ${prof_str} "$@"
}

pause_enter() {
  echo ""
  read -r -p "$(echo -e "${DIM}Tekan [Enter] untuk kembali ke menu...${NC}")" _
}

show_banner() {
  clear 2>/dev/null || true
  local app_name tier lan_ip
  app_name="$(get_env_val "APP_NAME" "SentraACS")"
  tier="$(get_env_val "INSTALL_TIER" "full")"
  lan_ip="$(detect_lan_ip)"
  echo -e "${CYAN}=============== ${WHITE}${app_name} CLI${CYAN} ==============================${NC}"
  echo -e "${DIM}  Host LAN: ${WHITE}${lan_ip}${DIM}  |  Tier: ${YELLOW}${tier^^}${DIM}  |  Path: ${ROOT_DIR}${NC}"
  echo -e "${CYAN}------------------------------------------------------------${NC}"
  printf " ${GREEN}(1)${NC}  %-30s ${CYAN}(9)${NC}  %s\n" "Restart semua layanan" "Ubah IP Lokal / Domain akses"
  printf " ${GREEN}(2)${NC}  %-30s ${CYAN}(10)${NC} %s\n" "Stop semua layanan" "Ubah port Web (HTTP)"
  printf " ${GREEN}(3)${NC}  %-30s ${CYAN}(11)${NC} %s\n" "Start semua layanan" "Lihat / Ganti RADIUS Secret"
  printf " ${GREEN}(4)${NC}  %-30s ${CYAN}(12)${NC} %s\n" "Update ke versi terbaru" "Ganti Mode (Lokal/HTTPS/Tunnel)"
  printf " ${YELLOW}(5)${NC}  %-30s ${CYAN}(13)${NC} %s\n" "Ganti password Superadmin" "Aktif/Matikan TR-069 / WAHA / VPN"
  printf " ${YELLOW}(6)${NC}  %-30s ${MAGENTA}(14)${NC} %s\n" "Ganti username Superadmin" "Lihat info default & MikroTik"
  printf " ${YELLOW}(7)${NC}  %-30s ${MAGENTA}(15)${NC} %s\n" "Reset limit login terkunci" "Backup database sekarang"
  printf " ${BLUE}(8)${NC}  %-30s ${MAGENTA}(16)${NC} %s\n" "Lihat log layanan & error" "Bersihkan cache & log Docker"
  printf " ${RED}(99)${NC} %-30s ${DIM}(0)  %s${NC}\n" "Uninstall SentraACS (Hapus)" "Keluar"
  echo -e "${CYAN}============================================================${NC}"
}

action_default_info() {
  local lan_ip domain http_port admin_user rad_secret rad_bind cwmp_bind mode tier extra
  lan_ip="$(detect_lan_ip)"
  domain="$(get_env_val "APP_DOMAIN" ":80")"
  http_port="$(get_env_val "APP_HTTP_PORT" "80")"
  admin_user="$(get_env_val "ADMIN_USERNAME" "admin")"
  rad_secret="$(get_env_val "RADIUS_DEFAULT_SECRET" "-")"
  rad_bind="$(get_env_val "RADIUS_BIND_IP" "127.0.0.1")"
  cwmp_bind="$(get_env_val "GENIEACS_CWMP_BIND_IP" "127.0.0.1")"
  mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  tier="$(get_env_val "INSTALL_TIER" "full")"
  extra="$(get_env_val "EXTRA_PROFILES" "radius")"

  local web_url="http://${lan_ip}"
  [[ "${http_port}" != "80" ]] && web_url="http://${lan_ip}:${http_port}"
  if [[ "${domain}" != ":80" && -n "${domain}" ]]; then
    if [[ "${mode}" == "public-vps" ]]; then
      web_url="https://${domain}"
    else
      web_url="http://${domain}"
    fi
  fi

  echo ""
  echo -e "${CYAN}==================================================================${NC}"
  echo -e "${WHITE}  SentraACS Default Info & Konfigurasi MikroTik${NC}"
  echo -e "${CYAN}==================================================================${NC}"
  echo -e "  ${GREEN}Dashboard Web URL   :${NC} ${WHITE}${web_url}${NC}"
  echo -e "  ${GREEN}URL Akses LAN       :${NC} ${WHITE}http://${lan_ip}$([[ "${http_port}" != "80" ]] && echo ":${http_port}")${NC}"
  echo -e "  ${GREEN}Username Superadmin :${NC} ${WHITE}${admin_user}${NC}"
  echo -e "  ${GREEN}Password Superadmin :${NC} ${DIM}(terenkripsi - gunakan menu 5 jika lupa)${NC}"
  echo -e "  ${GREEN}Mode & Tier         :${NC} ${YELLOW}${mode}${NC} | Tier: ${YELLOW}${tier}${NC} | Profil: ${extra}"
  echo ""
  echo -e "  ${CYAN}FreeRADIUS Server   :${NC} ${WHITE}${lan_ip}${NC} (Bind: ${rad_bind}, Port: 1812,1813/UDP)"
  echo -e "  ${CYAN}RADIUS Secret       :${NC} ${YELLOW}${rad_secret}${NC}"
  echo -e "  ${CYAN}TR-069 CWMP Bind    :${NC} ${cwmp_bind}:7547"
  echo ""
  echo -e "  ${WHITE}Copy-Paste di Terminal MikroTik (Winbox):${NC}"
  echo -e "  ${YELLOW}/radius add service=hotspot,ppp address=${lan_ip} secret=${rad_secret} timeout=3s${NC}"
  echo -e "  ${YELLOW}/radius incoming set accept=yes port=3799${NC}"
  echo ""
  echo -e "  ${DIM}Firewall Ports (jika UFW aktif): ${http_port}/tcp, 1812/udp, 1813/udp${NC}"
  echo -e "${CYAN}==================================================================${NC}"
}

action_reset_superadmin_password() {
  local admin_user new_pass
  admin_user="$(get_env_val "ADMIN_USERNAME" "admin")"
  read -r -p "$(echo -e "${YELLOW}Username target [${admin_user}]: ${NC}")" input_user
  admin_user="${input_user:-$admin_user}"
  read -r -s -p "$(echo -e "${YELLOW}Password baru (min. 8 karakter): ${NC}")" new_pass
  echo ""
  if [[ ${#new_pass} -lt 8 ]]; then
    echo -e "${RED}[ERROR] Password minimal 8 karakter.${NC}"
    return 1
  fi
  local pg_user pg_db esc_user esc_pass
  pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
  pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
  esc_user="${admin_user//\'/\'\'}"
  esc_pass="${new_pass//\'/\'\'}"

  run_with_spinner "Memperbarui password akun '${admin_user}' di PostgreSQL..." \
    docker exec -i sentraacs-postgres psql -U "${pg_user}" -d "${pg_db}" -v ON_ERROR_STOP=1 -c \
    "CREATE EXTENSION IF NOT EXISTS pgcrypto; UPDATE public.users SET password_hash = crypt('${esc_pass}', gen_salt('bf', 10)), is_active = true, updated_at = NOW() WHERE lower(username) = lower('${esc_user}') OR lower(email) = lower('${esc_user}');"
  if [[ $? -eq 0 ]]; then
    echo -e "${GREEN}[OK] Password untuk '${admin_user}' berhasil direset dan akun diaktifkan.${NC}"
  fi
}

action_change_superadmin_username() {
  local old_user new_user pg_user pg_db
  old_user="$(get_env_val "ADMIN_USERNAME" "admin")"
  read -r -p "$(echo -e "${YELLOW}Username lama [${old_user}]: ${NC}")" in_old
  old_user="${in_old:-$old_user}"
  read -r -p "$(echo -e "${YELLOW}Username baru: ${NC}")" new_user
  new_user="$(echo "${new_user}" | tr -d '[:space:]')"
  if [[ -z "${new_user}" ]]; then
    echo -e "${RED}[ERROR] Username baru tidak boleh kosong.${NC}"
    return 1
  fi
  pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
  pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
  run_with_spinner "Mengubah username '${old_user}' -> '${new_user}'..." \
    docker exec -i sentraacs-postgres psql -U "${pg_user}" -d "${pg_db}" -v ON_ERROR_STOP=1 -c \
    "UPDATE public.users SET username = '${new_user//\'/\'\'}', updated_at = NOW() WHERE lower(username) = lower('${old_user//\'/\'\'}');"
  if [[ $? -eq 0 ]]; then
    set_env_val "ADMIN_USERNAME" "${new_user}"
    echo -e "${GREEN}[OK] Username berhasil diubah menjadi '${new_user}'.${NC}"
  fi
}

action_change_ip_or_domain() {
  local cur_dom cur_rad cur_prof lan_ip new_dom new_rad new_cf_tok
  cur_dom="$(get_env_val "APP_DOMAIN" ":80")"
  cur_rad="$(get_env_val "RADIUS_BIND_IP" "0.0.0.0")"
  cur_prof="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  lan_ip="$(detect_lan_ip)"
  echo -e "${CYAN}Konfigurasi saat ini:${NC} Mode=${YELLOW}${cur_prof}${NC}, APP_DOMAIN=${WHITE}${cur_dom}${NC}, RADIUS_BIND_IP=${WHITE}${cur_rad}${NC}, IP LAN=${WHITE}${lan_ip}${NC}"
  read -r -p "Domain baru (mis. billing.ispanda.com) atau ':80' untuk IP [${cur_dom}]: " new_dom
  new_dom="${new_dom:-$cur_dom}"
  new_dom="${new_dom#https://}"
  new_dom="${new_dom#http://}"
  new_dom="${new_dom%/}"
  read -r -p "RADIUS Bind IP ('0.0.0.0' agar semua LAN/MikroTik bisa akses) [${cur_rad}]: " new_rad
  new_rad="${new_rad:-$cur_rad}"
  set_env_val "APP_DOMAIN" "${new_dom}"
  set_env_val "RADIUS_BIND_IP" "${new_rad}"

  local services="caddy freeradius sentraacs-app"
  if [[ "${cur_prof}" == *"local-cloudflare"* ]]; then
    set_env_val "CADDY_ADDRESS" ":80"
    read -r -p "Ganti CLOUDFLARE_TUNNEL_TOKEN juga? (kosongkan jika hanya ganti hostname): " new_cf_tok
    if [[ -n "${new_cf_tok}" ]]; then
      set_env_val "CLOUDFLARE_TUNNEL_TOKEN" "${new_cf_tok}"
      services="${services} cloudflared"
    fi
  fi

  # shellcheck disable=SC2086
  run_with_spinner "Menerapkan perubahan domain & layanan..." dc_cmd up -d --no-deps --force-recreate ${services}
  if [[ "${new_dom}" != ":80" && -n "${new_dom}" ]]; then
    echo ""
    echo -e "${GREEN}[OK] Domain aktif diperbarui menjadi: https://${new_dom}${NC}"
    echo -e "${YELLOW}[INFO] URL Callback Payment Gateway terbaru:${NC}"
    echo -e "       ${WHITE}https://${new_dom}/api/v1/public/payments/webhook/<provider>${NC}"
    echo -e "       ${DIM}(Perbarui juga URL Callback pada dashboard Payment Gateway Anda)${NC}"
  fi
}

action_change_web_port() {
  local cur_port new_port
  cur_port="$(get_env_val "APP_HTTP_PORT" "80")"
  read -r -p "$(echo -e "${YELLOW}Masukkan port HTTP Web baru [${cur_port}]: ${NC}")" new_port
  new_port="${new_port:-$cur_port}"
  if ! [[ "${new_port}" =~ ^[0-9]+$ ]] || [[ "${new_port}" -lt 1 || "${new_port}" -gt 65535 ]]; then
    echo -e "${RED}[ERROR] Port tidak valid.${NC}"
    return 1
  fi
  set_env_val "APP_HTTP_PORT" "${new_port}"
  run_with_spinner "Menerapkan port HTTP ${new_port} pada Caddy..." dc_cmd up -d --no-deps --force-recreate caddy
}

action_radius_secret() {
  local cur_sec new_sec
  cur_sec="$(get_env_val "RADIUS_DEFAULT_SECRET" "")"
  echo -e "${CYAN}RADIUS Secret saat ini:${NC} ${YELLOW}${cur_sec}${NC}"
  read -r -p "Masukkan secret baru (kosongkan untuk batal, 'rand' untuk acak): " new_sec
  if [[ -z "${new_sec}" ]]; then
    echo -e "${DIM}Tidak ada perubahan.${NC}"
    return 0
  fi
  if [[ "${new_sec}" == "rand" ]]; then
    new_sec="$(gen_secret)"
  fi
  set_env_val "RADIUS_DEFAULT_SECRET" "${new_sec}"
  run_with_spinner "Restart FreeRADIUS dengan secret baru..." dc_cmd up -d --no-deps --force-recreate freeradius
  echo -e "${GREEN}[OK] RADIUS Secret baru: ${YELLOW}${new_sec}${NC}"
}

action_switch_deploy_mode() {
  echo -e "${CYAN}Pilih Mode Deployment baru:${NC}"
  echo "  1) Lokal LAN (local-lan)"
  echo "  2) VPS Public HTTPS (public-vps)"
  echo "  3) Cloudflare Tunnel (local-cloudflare)"
  echo "  4) WireGuard Relay (local-relay)"
  read -r -p "Pilihan [1-4]: " ch
  case "${ch}" in
    1) set_env_val "DEPLOY_PROFILE" "local-lan"; set_env_val "APP_DOMAIN" ":80" ;;
    2)
      set_env_val "DEPLOY_PROFILE" "public-vps"
      read -r -p "Masukkan domain public (mis. panel.ispanda.com): " dom
      [[ -n "${dom}" ]] && set_env_val "APP_DOMAIN" "${dom}"
      ;;
    3)
      set_env_val "DEPLOY_PROFILE" "local-lan,local-cloudflare"
      set_env_val "DEPLOY_MODE" "local-lan,local-cloudflare"
      set_env_val "CADDY_ADDRESS" ":80"
      read -r -p "Domain publik Cloudflare Tunnel (mis. billing.ispanda.com): " cf_dom
      cf_dom="${cf_dom#https://}"
      cf_dom="${cf_dom#http://}"
      cf_dom="${cf_dom%/}"
      [[ -n "${cf_dom}" ]] && set_env_val "APP_DOMAIN" "${cf_dom}"
      read -r -p "Masukkan CLOUDFLARE_TUNNEL_TOKEN: " tok
      [[ -n "${tok}" ]] && set_env_val "CLOUDFLARE_TUNNEL_TOKEN" "${tok}"
      ;;
    4) set_env_val "DEPLOY_PROFILE" "local-relay" ;;
    *) echo -e "${RED}Pilihan tidak valid.${NC}"; return 1 ;;
  esac
  run_with_spinner "Menerapkan mode deployment baru..." dc_cmd up -d --remove-orphans
}

action_toggle_optional_services() {
  local extra
  extra="$(get_env_val "EXTRA_PROFILES" "radius")"
  echo -e "${CYAN}Profil aktif saat ini:${NC} ${YELLOW}${extra}${NC}"
  echo -e "${DIM}Catatan: TR-069 (MongoDB+GenieACS) & WAHA disarankan hanya untuk RAM >= 2 GB.${NC}"
  read -r -p "Aktifkan TR-069 (GenieACS + MongoDB)? [y/N]: " on_tr
  read -r -p "Aktifkan WhatsApp Gateway (WAHA)? [y/N]: " on_wa
  read -r -p "Aktifkan WireGuard (ROS7)? [y/N]: " on_wg
  read -r -p "Aktifkan OpenVPN (ROS6/7)? [y/N]: " on_ovpn
  read -r -p "Aktifkan Accel-PPP (SSTP/L2TP)? [y/N]: " on_accel
  local new_extra="radius"
  [[ "${on_tr,,}" == "y" ]] && new_extra="${new_extra},tr069"
  [[ "${on_wa,,}" == "y" ]] && new_extra="${new_extra},waha"
  [[ "${on_wg,,}" == "y" ]] && new_extra="${new_extra},vpn-wireguard"
  [[ "${on_ovpn,,}" == "y" ]] && new_extra="${new_extra},vpn-openvpn"
  [[ "${on_accel,,}" == "y" ]] && new_extra="${new_extra},vpn-accel"
  set_env_val "EXTRA_PROFILES" "${new_extra}"
  if [[ "${new_extra}" == *"tr069"* || "${new_extra}" == *"waha"* ]]; then
    set_env_val "INSTALL_TIER" "full"
  else
    set_env_val "INSTALL_TIER" "lite"
  fi
  run_with_spinner "Menyesuaikan layanan aktif (${new_extra})..." dc_cmd up -d --build --remove-orphans
}

action_backup_now() {
  local pg_user pg_db ts out_file
  pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
  pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
  ts="$(date +%Y%m%d-%H%M%S)"
  out_file="${ROOT_DIR}/backup-sentraacs-${ts}.sql.gz"
  run_with_spinner "Membuat backup PostgreSQL ke ${out_file}..." \
    bash -c "docker exec sentraacs-postgres pg_dump -U '${pg_user}' '${pg_db}' | gzip > '${out_file}'"
}

action_view_logs() {
  echo -e "${CYAN}Pilih layanan untuk dilihat log-nya (50 baris terakhir):${NC}"
  echo "  1) sentraacs-app (Aplikasi & API)"
  echo "  2) sentraacs-freeradius (Auth Hotspot/PPPoE)"
  echo "  3) sentraacs-caddy (Web Proxy)"
  echo "  4) sentraacs-postgres (Database)"
  read -r -p "Pilihan [1-4]: " lc
  local cname="sentraacs-app"
  case "${lc}" in
    2) cname="sentraacs-freeradius" ;;
    3) cname="sentraacs-caddy" ;;
    4) cname="sentraacs-postgres" ;;
  esac
  echo -e "${DIM}--- Log ${cname} ---${NC}"
  docker logs --tail 50 "${cname}" 2>&1 || true
}

action_uninstall() {
  echo ""
  echo -e "${RED}==================================================================${NC}"
  echo -e "${RED}  PERINGATAN: UNINSTALL SENTRAACS (HAPUS TOTAL)${NC}"
  echo -e "${RED}==================================================================${NC}"
  echo -e "  Tindakan ini akan ${RED}MENGHAPUS PERMANEN${NC}:"
  echo "   - Seluruh container SentraACS, FreeRADIUS, Caddy, GenieACS, WAHA"
  echo "   - Seluruh volume database (PostgreSQL, MongoDB, Sesi WA, Backup)"
  echo "   - File konfigurasi .env, service updater, dan perintah 'sentra'"
  echo "   - Direktori instalasi: ${ROOT_DIR}"
  echo ""
  read -r -p "$(echo -e "${YELLOW}Buat backup database terakhir ke /root sebelum hapus? [Y/n]: ${NC}")" do_bk
  do_bk="${do_bk:-Y}"
  if [[ "${do_bk,,}" == "y" ]]; then
    local pg_user pg_db ts bk_path
    pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
    pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
    ts="$(date +%Y%m%d-%H%M%S)"
    bk_path="/root/sentraacs-final-backup-${ts}.sql.gz"
    if docker ps --format '{{.Names}}' | grep -q '^sentraacs-postgres$'; then
      run_with_spinner "Menyimpan backup ke ${bk_path}..." \
        bash -c "docker exec sentraacs-postgres pg_dump -U '${pg_user}' '${pg_db}' | gzip > '${bk_path}'"
    else
      echo -e "${YELLOW}[WARN] Container postgres tidak aktif, backup dilewati.${NC}"
    fi
  fi

  echo ""
  read -r -p "$(echo -e "${RED}Ketik tepat 'HAPUS-SENTRAACS' untuk melanjutkan uninstall: ${NC}")" confirm_txt
  if [[ "${confirm_txt}" != "HAPUS-SENTRAACS" ]]; then
    echo -e "${GREEN}[BATAL] Uninstall dibatalkan. Data Anda tetap aman.${NC}"
    return 0
  fi

  read -r -p "Hapus juga seluruh image Docker stack SentraACS untuk mengosongkan disk? [Y/n]: " rm_img
  rm_img="${rm_img:-Y}"
  local down_rmi_flag=""
  if [[ "${rm_img,,}" == "y" ]]; then
    down_rmi_flag="--rmi all"
  fi

  run_with_spinner "Menghentikan & menghapus container + volume database..." \
    docker compose -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" \
    --profile public-vps --profile local-lan --profile local-cloudflare --profile local-relay \
    --profile radius --profile tr069 --profile waha --profile vpn-wireguard --profile vpn-openvpn --profile vpn-accel --profile dev-sim \
    down -v --remove-orphans ${down_rmi_flag}

  if [[ "${rm_img,,}" == "y" ]]; then
    run_with_spinner "Membersihkan sisa image Docker sentraacs..." \
      bash -c "docker images --format '{{.Repository}}:{{.Tag}}' | grep -E 'sentraacs/' | xargs -r docker rmi -f || true"
  fi

  if systemctl list-unit-files 2>/dev/null | grep -q 'sentraacs-updater'; then
    run_with_spinner "Menghapus service systemd sentraacs-updater..." \
      bash -c "systemctl disable --now sentraacs-updater.timer sentraacs-updater.service 2>/dev/null || true; rm -f /etc/systemd/system/sentraacs-updater.* /usr/local/bin/sentraacs-updater; systemctl daemon-reload 2>/dev/null || true"
  fi

  rm -rf /etc/sentraacs
  rm -f /usr/local/bin/sentra
  if [[ -f /etc/systemd/journald.conf.d/99-sentraacs.conf ]]; then
    rm -f /etc/systemd/journald.conf.d/99-sentraacs.conf
    systemctl restart systemd-journald >/dev/null 2>&1 || true
  fi

  if [[ -f /etc/snmp/snmpd.conf ]] && grep -q 'sentraacs_ro' /etc/snmp/snmpd.conf 2>/dev/null; then
    systemctl stop snmpd >/dev/null 2>&1 || true
    rm -f /etc/snmp/snmpd.conf
  fi

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    read -r -p "Tutup kembali port firewall UFW khusus SentraACS (RADIUS/TR-069/VPN)? [y/N]: " rm_ufw
    if [[ "${rm_ufw,,}" == "y" ]]; then
      for p in "1812/udp" "1813/udp" "3799/udp" "7547/tcp" "1194/tcp" "8443/tcp" "1701/udp" "51820/udp"; do
        ufw delete allow "${p}" >/dev/null 2>&1 || true
      done
    fi
  fi

  if [[ -f /swapfile ]] && grep -q '^/swapfile ' /etc/fstab 2>/dev/null; then
    read -r -p "Hapus /swapfile yang dibuat saat instalasi? [y/N]: " rm_swap
    if [[ "${rm_swap,,}" == "y" ]]; then
      swapoff /swapfile >/dev/null 2>&1 || true
      rm -f /swapfile
      sed -i '\|^/swapfile |d' /etc/fstab 2>/dev/null || true
    fi
  fi

  if [[ "${ROOT_DIR}" != "/" && "${ROOT_DIR}" != "/root" && "${ROOT_DIR}" != "/home" ]]; then
    read -r -p "$(echo -e "${YELLOW}Hapus folder instalasi '${ROOT_DIR}' dan seluruh script .sh sekarang? [Y/n]: ${NC}")" rm_dir
    rm_dir="${rm_dir:-Y}"
    if [[ "${rm_dir,,}" == "y" ]]; then
      cd /tmp || true
      rm -f /root/install.sh
      if rm -rf "${ROOT_DIR}"; then
        echo -e "${GREEN}[OK] Direktori ${ROOT_DIR} dan seluruh script dihapus.${NC}"
      else
        echo -e "${RED}[GAGAL] Tidak dapat menghapus ${ROOT_DIR}. Pastikan dijalankan sebagai root/sudo.${NC}"
        exit 1
      fi
    fi
  fi

  echo -e "${GREEN}[SELESAI] SentraACS telah di-uninstall sepenuhnya dari sistem.${NC}"
  exit 0
}

while true; do
  show_banner
  read -r -p "$(echo -e "${WHITE}Masukkan nomor perintah: ${NC}")" cmd_no
  case "${cmd_no}" in
    1) run_with_spinner "Me-restart semua layanan SentraACS..." dc_cmd restart; pause_enter ;;
    2) run_with_spinner "Menghentikan semua layanan SentraACS..." dc_cmd stop; pause_enter ;;
    3) run_with_spinner "Menjalankan semua layanan SentraACS..." dc_cmd up -d; pause_enter ;;
    4)
      run_with_spinner "Menarik image terbaru SentraACS..." dc_cmd pull
      run_with_spinner "Menerapkan pembaruan container..." dc_cmd up -d --remove-orphans
      pause_enter
      ;;
    5) action_reset_superadmin_password; pause_enter ;;
    6) action_change_superadmin_username; pause_enter ;;
    7) run_with_spinner "Mereset cache limit login..." dc_cmd restart sentraacs-app; pause_enter ;;
    8) action_view_logs; pause_enter ;;
    9) action_change_ip_or_domain; pause_enter ;;
    10) action_change_web_port; pause_enter ;;
    11) action_radius_secret; pause_enter ;;
    12) action_switch_deploy_mode; pause_enter ;;
    13) action_toggle_optional_services; pause_enter ;;
    14) action_default_info; pause_enter ;;
    15) action_backup_now; pause_enter ;;
    16) run_with_spinner "Membersihkan image & cache Docker tidak terpakai..." docker system prune -f; pause_enter ;;
    99) action_uninstall ;;
    0|q|exit) echo -e "${CYAN}Sampai jumpa!${NC}"; exit 0 ;;
    *) echo -e "${RED}Nomor perintah tidak dikenali.${NC}"; sleep 1 ;;
  esac
done
