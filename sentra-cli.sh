#!/usr/bin/env bash
set -uo pipefail

# ==============================================================================
# SentraACS Control Panel CLI (command: sentra)
# Focused on host lifecycle, updates, and Superadmin recovery.
# NBI Gateway, Remote Web UI ONT, RADIUS, and network policies are managed in Web UI.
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
    val="$(grep -E "^${key}=" "${ENV_FILE}" | tail -n 1 | cut -d'=' -f2- | tr -d '\r' || true)"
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

detect_lan_ip() {
  local ip
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
  if [[ -z "${ip}" ]]; then
    ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  fi
  echo "${ip:-127.0.0.1}"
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

build_profile_args() {
  local deploy_mode extra_profiles
  deploy_mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  extra_profiles="$(get_env_val "EXTRA_PROFILES" "radius")"
  local args=()
  local p
  IFS=',' read -ra mode_list <<< "${deploy_mode}"
  for p in "${mode_list[@]}"; do
    p="$(echo "${p}" | tr -d '[:space:]')"
    [[ -n "${p}" ]] && args+=(--profile "${p}")
  done
  IFS=',' read -ra list <<< "${extra_profiles}"
  for p in "${list[@]}"; do
    p="$(echo "${p}" | tr -d '[:space:]')"
    [[ -n "${p}" ]] && args+=(--profile "${p}")
  done
  if docker inspect sentraacs-freeradius >/dev/null 2>&1 && [[ " ${args[*]} " != *"--profile radius "* ]]; then
    args+=(--profile radius)
  fi
  if docker inspect rustacs >/dev/null 2>&1 && [[ " ${args[*]} " != *"--profile tr069 "* ]]; then
    args+=(--profile tr069)
  fi
  echo "${args[*]}"
}

compose_file_args() {
  local deploy_mode
  deploy_mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  local args=(-f "${COMPOSE_FILE}")
  if [[ ",${deploy_mode}," == *",local-lan,"* && -f "${ROOT_DIR}/docker-compose.lan-cwmp.yml" ]]; then
    args+=(-f "${ROOT_DIR}/docker-compose.lan-cwmp.yml")
  fi
  if [[ -f "${ROOT_DIR}/docker-compose.override.yml" ]]; then
    args+=(-f "${ROOT_DIR}/docker-compose.override.yml")
  fi
  echo "${args[*]}"
}

append_profile_once_str() {
  local prof_str_val="$1"
  local profile_name="$2"
  if [[ " ${prof_str_val} " != *"--profile ${profile_name} "* ]]; then
    prof_str_val="${prof_str_val} --profile ${profile_name}"
  fi
  echo "${prof_str_val}"
}

migrate_legacy_docker_networks_if_needed() {
  local file_str prof_str project=""
  file_str="$(compose_file_args)"
  prof_str="$(build_profile_args)"
  project="$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' sentraacs-app 2>/dev/null || true)"
  if [[ -z "${project}" ]]; then
    project="$(basename "${ROOT_DIR}" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9_-')"
  fi

  local specs=(
    "sentra_edge:172.29.21.0/24"
    "sentra_internal:172.29.22.0/24"
    "sentra_acs_access:172.29.20.0/24"
  )
  local mismatched=()
  local spec suffix want_sub net_name cur_sub
  for spec in "${specs[@]}"; do
    suffix="${spec%%:*}"
    want_sub="${spec#*:}"
    net_name="${project}_${suffix}"
    if ! docker network inspect "${net_name}" >/dev/null 2>&1; then
      continue
    fi
    cur_sub="$(docker network inspect "${net_name}" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null | tr -d '[:space:]')"
    if [[ -n "${cur_sub}" && "${cur_sub}" != "${want_sub}" ]]; then
      mismatched+=("${net_name}")
    fi
  done

  if [[ "${#mismatched[@]}" -eq 0 ]]; then
    return 0
  fi

  local deploy_mode
  deploy_mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  docker inspect sentraacs-freeradius >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "radius")"
  docker inspect rustacs >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "tr069")"
  docker inspect sentraacs-waha >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "waha")"
  docker inspect sentraacs-accel-ppp >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "vpn-accel")"
  docker inspect sentraacs-openvpn >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "vpn-openvpn")"
  docker inspect sentraacs-wireguard >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "vpn-wireguard")"
  docker inspect sentraacs-cloudflared >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "local-cloudflare")"
  docker inspect sentraacs-relay-wg >/dev/null 2>&1 && prof_str="$(append_profile_once_str "${prof_str}" "local-relay")"
  if docker inspect sentraacs-caddy >/dev/null 2>&1; then
    if [[ ",${deploy_mode}," == *",local-lan,"* ]]; then
      prof_str="$(append_profile_once_str "${prof_str}" "local-lan")"
    else
      prof_str="$(append_profile_once_str "${prof_str}" "public-vps")"
    fi
  fi

  local ext_links=()
  local cname
  for net_name in "${mismatched[@]}"; do
    while IFS= read -r cname; do
      [[ -z "${cname}" ]] && continue
      if [[ ! "${cname}" =~ ^(sentraacs-|rustacs$) ]]; then
        ext_links+=("${net_name}|${cname}")
        docker network disconnect "${net_name}" "${cname}" >/dev/null 2>&1 || true
      fi
    done < <(docker network inspect "${net_name}" --format '{{range .Containers}}{{.Name}}{{"\n"}}{{end}}' 2>/dev/null || true)
  done

  echo -e "  ${YELLOW}[MIGRASI]${NC} Memigrasikan subnet network Docker lama (${mismatched[*]}) tanpa menghapus volume..."
  # shellcheck disable=SC2086
  docker compose ${file_str} --env-file "${ENV_FILE}" ${prof_str} stop >/dev/null || return 1
  # shellcheck disable=SC2086
  docker compose ${file_str} --env-file "${ENV_FILE}" ${prof_str} rm -f >/dev/null || return 1
  for net_name in "${mismatched[@]}"; do
    docker network rm "${net_name}" >/dev/null || return 1
  done
  # shellcheck disable=SC2086
  docker compose ${file_str} --env-file "${ENV_FILE}" ${prof_str} up -d >/dev/null || return 1

  local entry
  for entry in "${ext_links[@]:-}"; do
    [[ -z "${entry}" ]] && continue
    net_name="${entry%%|*}"
    cname="${entry#*|}"
    docker network connect "${net_name}" "${cname}" >/dev/null 2>&1 || true
  done
  return 0
}

dc_cmd() {
  local prof_str file_str
  prof_str="$(build_profile_args)"
  file_str="$(compose_file_args)"
  # shellcheck disable=SC2086
  docker compose ${file_str} --env-file "${ENV_FILE}" ${prof_str} "$@"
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
  echo -e "${DIM}  Host: ${WHITE}${lan_ip}${DIM}  |  Tier: ${YELLOW}${tier^^}${DIM}  |  Path: ${ROOT_DIR}${NC}"
  echo -e "${CYAN}------------------------------------------------------------${NC}"
  printf " ${GREEN}(1)${NC}  %-30s ${YELLOW}(6)${NC}  %s\n" "Restart semua layanan" "Ganti username Superadmin"
  printf " ${GREEN}(2)${NC}  %-30s ${CYAN}(7)${NC}  %s\n" "Stop semua layanan" "Domain, Mode & Port Web"
  printf " ${GREEN}(3)${NC}  %-30s ${CYAN}(8)${NC}  %s\n" "Start semua layanan" "Layanan Opsional (TR069/WA/VPN)"
  printf " ${GREEN}(4)${NC}  %-30s ${MAGENTA}(9)${NC}  %s\n" "Update ke versi terbaru" "Info Akses & Log Layanan"
  printf " ${YELLOW}(5)${NC}  %-30s ${MAGENTA}(10)${NC} %s\n" "Reset password Superadmin" "Backup DB & Cache Docker"
  printf " ${RED}(99)${NC} %-30s ${DIM}(0)  %s${NC}\n" "Uninstall SentraACS (Hapus)" "Keluar"
  echo -e "${CYAN}============================================================${NC}"
}

detect_primary_superadmin() {
  local pg_user pg_db row
  pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
  pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
  if ! docker ps --format '{{.Names}}' | grep -q '^sentraacs-postgres$'; then
    echo -e "${RED}[ERROR] Container sentraacs-postgres belum berjalan. Jalankan menu (3) dulu.${NC}" >&2
    return 1
  fi
  row="$(docker exec -i sentraacs-postgres psql -U "${pg_user}" -d "${pg_db}" -t -A -F '|' -c \
    "SELECT COALESCE(username, ''), COALESCE(email, '') FROM public.users WHERE role = 'superadmin' ORDER BY created_at ASC LIMIT 1;" 2>/dev/null | head -n1 | tr -d '\r' || true)"
  if [[ -z "${row}" ]]; then
    echo -e "${RED}[ERROR] Akun dengan role 'superadmin' tidak ditemukan di PostgreSQL.${NC}" >&2
    return 1
  fi
  echo "${row}"
}

action_reset_superadmin_password() {
  local sa_row sa_user sa_email new_pass confirm_pass pg_user pg_db sql_out
  sa_row="$(detect_primary_superadmin)" || return 1
  sa_user="${sa_row%%|*}"
  sa_email="${sa_row#*|}"

  echo -e "${CYAN}Akun Superadmin terdeteksi:${NC} ${WHITE}${sa_user}${NC} (${sa_email})"
  read -r -s -p "$(echo -e "${YELLOW}Password baru Superadmin (min. 8 karakter): ${NC}")" new_pass
  echo ""
  if [[ ${#new_pass} -lt 8 ]]; then
    echo -e "${RED}[ERROR] Password minimal 8 karakter.${NC}"
    return 1
  fi
  read -r -s -p "$(echo -e "${YELLOW}Ulangi password baru: ${NC}")" confirm_pass
  echo ""
  if [[ "${new_pass}" != "${confirm_pass}" ]]; then
    echo -e "${RED}[ERROR] Konfirmasi password tidak cocok.${NC}"
    return 1
  fi

  pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
  pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
  sql_out="$(docker exec -i sentraacs-postgres psql -U "${pg_user}" -d "${pg_db}" -v ON_ERROR_STOP=1 \
    -v target_user="${sa_user}" -v new_pass="${new_pass}" <<'SQL'
CREATE EXTENSION IF NOT EXISTS pgcrypto;
UPDATE public.users
SET password_hash = crypt(:'new_pass', gen_salt('bf', 10)),
    is_active = true,
    updated_at = NOW()
WHERE role = 'superadmin' AND lower(username) = lower(:'target_user');
SQL
  )"
  if [[ $? -ne 0 ]] || ! echo "${sql_out}" | grep -qE '^UPDATE 1$'; then
    echo -e "${RED}[ERROR] Gagal memperbarui password Superadmin di database.${NC}"
    return 1
  fi

  run_with_spinner "Membuka kunci limit login & menyegarkan layanan..." dc_cmd restart sentraacs-app
  echo -e "${GREEN}[OK] Password Superadmin '${sa_user}' berhasil direset & limit login dibuka.${NC}"
}

action_change_superadmin_username() {
  local sa_row old_user new_user pg_user pg_db sql_out
  sa_row="$(detect_primary_superadmin)" || return 1
  old_user="${sa_row%%|*}"

  echo -e "${CYAN}Username Superadmin saat ini:${NC} ${WHITE}${old_user}${NC}"
  read -r -p "$(echo -e "${YELLOW}Username Superadmin baru: ${NC}")" new_user
  new_user="$(echo "${new_user}" | tr -d '[:space:]')"
  if [[ -z "${new_user}" ]]; then
    echo -e "${RED}[ERROR] Username baru tidak boleh kosong.${NC}"
    return 1
  fi

  pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
  pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
  sql_out="$(docker exec -i sentraacs-postgres psql -U "${pg_user}" -d "${pg_db}" -v ON_ERROR_STOP=1 \
    -v old_user="${old_user}" -v new_user="${new_user}" <<'SQL'
UPDATE public.users
SET username = :'new_user',
    updated_at = NOW()
WHERE role = 'superadmin' AND lower(username) = lower(:'old_user');
SQL
  )"
  if [[ $? -ne 0 ]] || ! echo "${sql_out}" | grep -qE '^UPDATE 1$'; then
    echo -e "${RED}[ERROR] Gagal mengubah username Superadmin.${NC}"
    return 1
  fi

  set_env_val "ADMIN_USERNAME" "${new_user}"
  echo -e "${GREEN}[OK] Username Superadmin berhasil diubah menjadi '${new_user}'.${NC}"
}

apply_domain_subdomains_hint() {
  local dom="$1"
  local mode="${2:-$(get_env_val "DEPLOY_PROFILE" "public-vps")}"
  local root_dom
  root_dom="$(derive_root_domain "${dom}")"
  if [[ -z "${root_dom}" ]]; then
    return 0
  fi
  local cur_nbi cur_rem
  cur_nbi="$(get_env_val "NBI_DOMAIN" "")"
  cur_rem="$(get_env_val "REMOTE_PROXY_DOMAIN" "")"
  [[ -z "${cur_nbi}" ]] && set_env_val "NBI_DOMAIN" "nbi.${root_dom}"
  [[ -z "${cur_rem}" || "${cur_rem}" == "remote.${root_dom}" ]] && set_env_val "REMOTE_PROXY_DOMAIN" "${root_dom}"
}

ensure_public_vps_ufw() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 80/tcp >/dev/null 2>&1 || true
    ufw allow 443/tcp >/dev/null 2>&1 || true
    ufw allow 443/udp >/dev/null 2>&1 || true
    ufw allow 8758/tcp >/dev/null 2>&1 || true
  fi
}

ensure_local_lan_ufw() {
  local extra mode
  extra="$(get_env_val "EXTRA_PROFILES" "radius")"
  mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    if [[ ",${extra}," == *",tr069,"* ]]; then
      ufw allow 7547/tcp >/dev/null 2>&1 || true
    fi
    if [[ "${mode}" == "local-lan" ]]; then
      ufw allow 18900:18909/tcp >/dev/null 2>&1 || true
    fi
  fi
}

action_domain_mode_port() {
  local cur_dom cur_rad cur_prof cur_port lan_ip
  cur_dom="$(get_env_val "APP_DOMAIN" ":80")"
  cur_rad="$(get_env_val "RADIUS_BIND_IP" "0.0.0.0")"
  cur_prof="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  cur_port="$(get_env_val "APP_HTTP_PORT" "80")"
  lan_ip="$(detect_lan_ip)"

  echo -e "${CYAN}Pengaturan Jaringan Host saat ini:${NC}"
  echo -e "  Mode=${YELLOW}${cur_prof}${NC}, APP_DOMAIN=${WHITE}${cur_dom}${NC}, Port HTTP=${WHITE}${cur_port}${NC}, RADIUS_BIND=${WHITE}${cur_rad}${NC}"
  echo ""
  echo "  1) Ubah Domain & IP RADIUS"
  echo "  2) Ganti Mode Deployment (Lokal LAN / VPS HTTPS / Cloudflare Tunnel / WireGuard Relay)"
  echo "  3) Ubah Port HTTP Web (khusus mode non-HTTPS / LAN)"
  echo "  0) Kembali"
  read -r -p "Pilihan [0-3]: " sub_ch

  case "${sub_ch}" in
    1)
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
        read -r -p "Ganti CLOUDFLARE_TUNNEL_TOKEN juga? (kosongkan jika tidak berubah): " new_cf_tok
        if [[ -n "${new_cf_tok}" ]]; then
          set_env_val "CLOUDFLARE_TUNNEL_TOKEN" "${new_cf_tok}"
          services="${services} cloudflared"
        fi
      else
        set_env_val "CADDY_ADDRESS" ""
        if [[ "${cur_prof}" == *"public-vps"* ]]; then
          ensure_public_vps_ufw
        fi
      fi
      apply_domain_subdomains_hint "${new_dom}"
      # shellcheck disable=SC2086
      run_with_spinner "Menerapkan perubahan domain & layanan..." dc_cmd up -d --no-deps --force-recreate ${services}
      if [[ "${new_dom}" != ":80" && -n "${new_dom}" ]]; then
        echo -e "${GREEN}[OK] Domain aktif diperbarui menjadi: https://${new_dom}${NC}"
        echo -e "${DIM}Atur subdomain NBI Gateway & Remote Web UI langsung lewat Web Dashboard -> Pengaturan Sistem -> Server & Backup -> ACS Engine.${NC}"
      fi
      ;;
    2)
      echo -e "${CYAN}Pilih Mode Deployment baru:${NC}"
      echo "  1) Lokal LAN (local-lan)"
      echo "  2) VPS Public HTTPS (public-vps)"
      echo "  3) Cloudflare Tunnel (local-cloudflare)"
      echo "  4) WireGuard Relay (local-relay)"
      read -r -p "Pilihan [1-4]: " ch
      case "${ch}" in
        1)
          set_env_val "DEPLOY_PROFILE" "local-lan"
          set_env_val "DEPLOY_MODE" "local-lan"
          set_env_val "APP_DOMAIN" ":80"
          set_env_val "CADDY_ADDRESS" ""
          set_env_val "LOCAL_LAN_IP" "${lan_ip}"
          ensure_local_lan_ufw
          ;;
        2)
          set_env_val "DEPLOY_PROFILE" "public-vps"
          set_env_val "DEPLOY_MODE" "public-vps"
          set_env_val "CADDY_ADDRESS" ""
          read -r -p "Masukkan domain public (mis. panel.ispanda.com): " dom
          dom="${dom#https://}"
          dom="${dom#http://}"
          dom="${dom%/}"
          [[ -n "${dom}" ]] && set_env_val "APP_DOMAIN" "${dom}"
          [[ -n "${dom}" ]] && apply_domain_subdomains_hint "${dom}" "public-vps"
          ensure_public_vps_ufw
          ;;
        3)
          set_env_val "DEPLOY_PROFILE" "local-lan,local-cloudflare"
          set_env_val "DEPLOY_MODE" "local-lan,local-cloudflare"
          set_env_val "CADDY_ADDRESS" ":80"
          set_env_val "LOCAL_LAN_IP" "${lan_ip}"
          read -r -p "Domain publik Cloudflare Tunnel (mis. billing.ispanda.com): " cf_dom
          cf_dom="${cf_dom#https://}"
          cf_dom="${cf_dom#http://}"
          cf_dom="${cf_dom%/}"
          [[ -n "${cf_dom}" ]] && set_env_val "APP_DOMAIN" "${cf_dom}"
          [[ -n "${cf_dom}" ]] && apply_domain_subdomains_hint "${cf_dom}" "local-lan,local-cloudflare"
          read -r -p "Masukkan CLOUDFLARE_TUNNEL_TOKEN: " tok
          [[ -n "${tok}" ]] && set_env_val "CLOUDFLARE_TUNNEL_TOKEN" "${tok}"
          ensure_local_lan_ufw
          ;;
        4)
          set_env_val "DEPLOY_PROFILE" "local-relay"
          set_env_val "DEPLOY_MODE" "local-relay"
          set_env_val "CADDY_ADDRESS" ""
          ;;
        *)
          echo -e "${RED}Pilihan tidak valid.${NC}"
          return 1
          ;;
      esac
      run_with_spinner "Menerapkan mode deployment baru..." dc_cmd up -d --remove-orphans
      ;;
    3)
      read -r -p "$(echo -e "${YELLOW}Masukkan port HTTP Web baru [${cur_port}]: ${NC}")" new_port
      new_port="${new_port:-$cur_port}"
      if ! [[ "${new_port}" =~ ^[0-9]+$ ]] || [[ "${new_port}" -lt 1 || "${new_port}" -gt 65535 ]]; then
        echo -e "${RED}[ERROR] Port tidak valid.${NC}"
        return 1
      fi
      set_env_val "APP_HTTP_PORT" "${new_port}"
      run_with_spinner "Menerapkan port HTTP ${new_port} pada Caddy..." dc_cmd up -d --no-deps --force-recreate caddy
      ;;
    0) return 0 ;;
    *) echo -e "${RED}Pilihan tidak valid.${NC}"; return 1 ;;
  esac
}

prompt_toggle_default() {
  local label="$1"
  local cur_on="$2"
  local ans
  if [[ "${cur_on}" == "1" ]]; then
    read -r -p "  ${label} [saat ini: ON] — Pertahankan/aktifkan? [Y/n]: " ans
    ans="${ans:-Y}"
  else
    read -r -p "  ${label} [saat ini: OFF] — Aktifkan? [y/N]: " ans
    ans="${ans:-N}"
  fi
  if [[ "${ans,,}" == "y" ]]; then
    echo "1"
  else
    echo "0"
  fi
}

action_toggle_optional_services() {
  local extra c_tr c_wa c_wg c_ovpn c_acc on_tr on_wa on_wg on_ovpn on_acc
  extra="$(get_env_val "EXTRA_PROFILES" "radius")"
  c_tr=0; c_wa=0; c_wg=0; c_ovpn=0; c_acc=0
  [[ ",${extra}," == *",tr069,"* ]] && c_tr=1
  [[ ",${extra}," == *",waha,"* ]] && c_wa=1
  [[ ",${extra}," == *",vpn-wireguard,"* ]] && c_wg=1
  [[ ",${extra}," == *",vpn-openvpn,"* ]] && c_ovpn=1
  [[ ",${extra}," == *",vpn-accel,"* ]] && c_acc=1

  echo -e "${CYAN}Profil aktif saat ini:${NC} ${YELLOW}${extra}${NC}"
  echo -e "${DIM}Tekan [Enter] untuk mempertahankan status saat ini.${NC}"
  on_tr="$(prompt_toggle_default "TR-069 (RustACS Engine)" "${c_tr}")"
  on_wa="$(prompt_toggle_default "WhatsApp Gateway (WAHA)" "${c_wa}")"
  on_wg="$(prompt_toggle_default "WireGuard (ROS7 - UDP 51820)" "${c_wg}")"
  on_ovpn="$(prompt_toggle_default "OpenVPN (ROS6/7 - TCP 1194)" "${c_ovpn}")"
  on_acc="$(prompt_toggle_default "Accel-PPP (SSTP 8443/tcp & L2TP 1701/udp)" "${c_acc}")"

  local new_extra="radius"
  [[ "${on_tr}" == "1" ]] && new_extra="${new_extra},tr069"
  [[ "${on_wa}" == "1" ]] && new_extra="${new_extra},waha"
  [[ "${on_wg}" == "1" ]] && new_extra="${new_extra},vpn-wireguard"
  [[ "${on_ovpn}" == "1" ]] && new_extra="${new_extra},vpn-openvpn"
  [[ "${on_acc}" == "1" ]] && new_extra="${new_extra},vpn-accel"

  set_env_val "EXTRA_PROFILES" "${new_extra}"
  if [[ "${on_tr}" == "1" || "${on_wa}" == "1" ]]; then
    set_env_val "INSTALL_TIER" "full"
  else
    set_env_val "INSTALL_TIER" "lite"
  fi

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    local mode
    mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
    if [[ "${on_tr}" == "1" && ",${mode}," == *",local-lan,"* ]]; then
      ufw allow 7547/tcp >/dev/null 2>&1 || true
    fi
    [[ "${on_wg}" == "1" ]] && ufw allow 51820/udp >/dev/null 2>&1 || true
    [[ "${on_ovpn}" == "1" ]] && ufw allow 1194/tcp >/dev/null 2>&1 || true
    [[ "${on_acc}" == "1" ]] && { ufw allow 8443/tcp >/dev/null 2>&1 || true; ufw allow 1701/udp >/dev/null 2>&1 || true; }
  fi

  run_with_spinner "Menyesuaikan layanan aktif (${new_extra})..." dc_cmd up -d --build --remove-orphans
}

action_update_system() {
  local extra pull_list=("sentraacs-app")
  extra="$(get_env_val "EXTRA_PROFILES" "radius")"
  if [[ ",${extra}," == *",tr069,"* ]] || docker inspect rustacs >/dev/null 2>&1; then
    pull_list+=("rustacs")
  fi
  if [[ ",${extra}," == *",radius,"* ]] || docker inspect sentraacs-freeradius >/dev/null 2>&1; then
    pull_list+=("freeradius")
  fi

  if [[ -d "${ROOT_DIR}/.git" ]] && command -v git >/dev/null 2>&1; then
    run_with_spinner "Menarik pembaruan konfigurasi deploy..." git -C "${ROOT_DIR}" pull --ff-only || true
  else
    run_with_spinner "Menyinkronkan konfigurasi & skrip deploy..." bash -c '
      root_dir="$1"
      tmp_compose="${root_dir}/docker-compose.yml.tmp"
      if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/docker-compose.yml" -o "${tmp_compose}" && [[ -s "${tmp_compose}" ]]; then
        mv -f "${tmp_compose}" "${root_dir}/docker-compose.yml"
      else
        rm -f "${tmp_compose}"
      fi
      tmp_lan="${root_dir}/docker-compose.lan-cwmp.yml.tmp"
      if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/docker-compose.lan-cwmp.yml" -o "${tmp_lan}" && [[ -s "${tmp_lan}" ]]; then
        mv -f "${tmp_lan}" "${root_dir}/docker-compose.lan-cwmp.yml"
      else
        rm -f "${tmp_lan}"
      fi
      tmp_updater="${root_dir}/sentraacs-updater.sh.tmp"
      if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/sentraacs-updater.sh" -o "${tmp_updater}" && [[ -s "${tmp_updater}" ]] && bash -n "${tmp_updater}"; then
        chmod +x "${tmp_updater}" 2>/dev/null || true
        mv -f "${tmp_updater}" "${root_dir}/sentraacs-updater.sh"
      else
        rm -f "${tmp_updater}"
      fi
      tmp_cli="${root_dir}/sentra-cli.sh.tmp"
      if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/sentra-cli.sh" -o "${tmp_cli}" && [[ -s "${tmp_cli}" ]] && bash -n "${tmp_cli}"; then
        chmod +x "${tmp_cli}" 2>/dev/null || true
        mv -f "${tmp_cli}" "${root_dir}/sentra-cli.sh"
      else
        rm -f "${tmp_cli}"
      fi
    ' _ "${ROOT_DIR}" || true
  fi
  if docker inspect sentraacs-accel-ppp >/dev/null 2>&1 || [[ ",${extra}," == *",vpn-accel,"* ]]; then
    pull_list+=("accel-ppp")
  fi
  if docker inspect sentraacs-openvpn >/dev/null 2>&1 || [[ ",${extra}," == *",vpn-openvpn,"* ]]; then
    pull_list+=("openvpn")
  fi

  set_env_val "SENTRAACS_VERSION" "latest"
  mkdir -p "${ROOT_DIR}/caddy-sites" "${ROOT_DIR}/updater"
  run_with_spinner "Mengunduh image terbaru SentraACS (${pull_list[*]})..." dc_cmd pull --ignore-buildable "${pull_list[@]}"
  migrate_legacy_docker_networks_if_needed || { echo -e "${RED}[ERROR] Gagal migrasi subnet network Docker.${NC}"; return 1; }
  run_with_spinner "Menerapkan pembaruan container..." dc_cmd up -d --remove-orphans
}

action_info_and_logs() {
  echo "  1) Tampilkan Info Akses Default & MikroTik"
  echo "  2) Lihat Log Layanan (50 baris terakhir)"
  echo "  0) Kembali"
  read -r -p "Pilihan [0-2]: " ch
  case "${ch}" in
    1)
      local lan_ip domain http_port admin_user rad_secret rad_bind mode tier extra cwmp_info web_url
      lan_ip="$(detect_lan_ip)"
      domain="$(get_env_val "APP_DOMAIN" ":80")"
      http_port="$(get_env_val "APP_HTTP_PORT" "80")"
      admin_user="$(get_env_val "ADMIN_USERNAME" "admin")"
      rad_secret="$(get_env_val "RADIUS_DEFAULT_SECRET" "-")"
      rad_bind="$(get_env_val "RADIUS_BIND_IP" "127.0.0.1")"
      mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
      tier="$(get_env_val "INSTALL_TIER" "full")"
      extra="$(get_env_val "EXTRA_PROFILES" "radius")"

      if [[ ",${mode}," == *",local-lan,"* ]]; then
        cwmp_info="${lan_ip}:7547 (LAN Bind + Basic Auth)"
      else
        cwmp_info="Internal VPN Tunnel saja (0 port publik)"
      fi

      web_url="http://${lan_ip}"
      [[ "${http_port}" != "80" ]] && web_url="http://${lan_ip}:${http_port}"
      if [[ "${domain}" != ":80" && -n "${domain}" ]]; then
        if [[ "${mode}" == "public-vps" || "${mode}" == *"local-cloudflare"* ]]; then
          web_url="https://${domain}"
        else
          web_url="http://${domain}"
        fi
      fi

      echo ""
      echo -e "${CYAN}==================================================================${NC}"
      echo -e "${WHITE}  SentraACS Default Info & Konfigurasi${NC}"
      echo -e "${CYAN}==================================================================${NC}"
      echo -e "  ${GREEN}Dashboard Web URL   :${NC} ${WHITE}${web_url}${NC}"
      echo -e "  ${GREEN}Username Superadmin :${NC} ${WHITE}${admin_user}${NC}"
      echo -e "  ${GREEN}Password Superadmin :${NC} ${DIM}(gunakan menu 5 untuk reset cepat)${NC}"
      echo -e "  ${GREEN}Mode & Tier         :${NC} ${YELLOW}${mode}${NC} | Tier: ${YELLOW}${tier}${NC} | Profil: ${extra}"
      echo -e "  ${CYAN}FreeRADIUS Server   :${NC} ${WHITE}${lan_ip}${NC} (Bind: ${rad_bind}, Port: 1812,1813/UDP)"
      echo -e "  ${CYAN}RADIUS Secret       :${NC} ${YELLOW}${rad_secret}${NC}"
      echo -e "  ${CYAN}RustACS CWMP 7547   :${NC} ${cwmp_info}"
      echo -e "  ${CYAN}NBI & Remote ONT    :${NC} ${DIM}Konfigurasi penuh lewat Web -> Pengaturan -> Server GenieACS${NC}"
      echo -e "${CYAN}==================================================================${NC}"
      ;;
    2)
      echo -e "${CYAN}Pilih layanan (50 baris terakhir):${NC}"
      echo "  1) sentraacs-app      6) sentraacs-accel-ppp (SSTP/L2TP)"
      echo "  2) rustacs            7) sentraacs-openvpn"
      echo "  3) sentraacs-caddy    8) sentraacs-wireguard"
      echo "  4) sentraacs-postgres 9) sentraacs-waha"
      echo "  5) sentraacs-freeradius"
      read -r -p "Pilihan [1-9]: " lc
      local cname="sentraacs-app"
      case "${lc}" in
        2) cname="rustacs" ;;
        3) cname="sentraacs-caddy" ;;
        4) cname="sentraacs-postgres" ;;
        5) cname="sentraacs-freeradius" ;;
        6) cname="sentraacs-accel-ppp" ;;
        7) cname="sentraacs-openvpn" ;;
        8) cname="sentraacs-wireguard" ;;
        9) cname="sentraacs-waha" ;;
      esac
      echo -e "${DIM}--- Log ${cname} ---${NC}"
      docker logs --tail 50 "${cname}" 2>&1 || true
      ;;
  esac
}

action_backup_and_prune() {
  echo "  1) Backup PostgreSQL sekarang (.sql.gz)"
  echo "  2) Bersihkan cache & image Docker tidak terpakai"
  echo "  0) Kembali"
  read -r -p "Pilihan [0-2]: " ch
  case "${ch}" in
    1)
      local pg_user pg_db ts out_file
      pg_user="$(get_env_val "POSTGRES_USER" "sentraacs")"
      pg_db="$(get_env_val "POSTGRES_DB" "sentraacs")"
      ts="$(date +%Y%m%d-%H%M%S)"
      out_file="${ROOT_DIR}/backup-sentraacs-${ts}.sql.gz"
      run_with_spinner "Membuat backup PostgreSQL ke ${out_file}..." \
        bash -c "docker exec sentraacs-postgres pg_dump -U '${pg_user}' '${pg_db}' | gzip > '${out_file}'"
      ;;
    2)
      run_with_spinner "Membersihkan image & cache Docker tidak terpakai..." docker system prune -f
      ;;
  esac
}

action_uninstall() {
  echo ""
  echo -e "${RED}==================================================================${NC}"
  echo -e "${RED}  PERINGATAN: UNINSTALL SENTRAACS (HAPUS TOTAL)${NC}"
  echo -e "${RED}==================================================================${NC}"
  echo -e "  Tindakan ini akan ${RED}MENGHAPUS PERMANEN${NC}:"
  echo "   - Seluruh container SentraACS, FreeRADIUS, Caddy, RustACS, WAHA"
  echo "   - Seluruh volume database (PostgreSQL, RustACS SQLite, Sesi WA, Backup)"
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
    --profile radius --profile tr069 --profile waha --profile vpn-wireguard --profile vpn-openvpn --profile vpn-accel \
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
    read -r -p "Tutup kembali port firewall UFW khusus SentraACS (RADIUS/NBI/VPN)? [y/N]: " rm_ufw
    if [[ "${rm_ufw,,}" == "y" ]]; then
      for p in "1812/udp" "1813/udp" "3799/udp" "7547/tcp" "8758/tcp" "1194/tcp" "8443/tcp" "1701/udp" "51820/udp" "18900:18909/tcp"; do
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
    4) action_update_system; pause_enter ;;
    5) action_reset_superadmin_password; pause_enter ;;
    6) action_change_superadmin_username; pause_enter ;;
    7) action_domain_mode_port; pause_enter ;;
    8) action_toggle_optional_services; pause_enter ;;
    9) action_info_and_logs; pause_enter ;;
    10) action_backup_and_prune; pause_enter ;;
    99) action_uninstall ;;
    0|q|exit) echo -e "${CYAN}Sampai jumpa!${NC}"; exit 0 ;;
    *) echo -e "${RED}Nomor perintah tidak dikenali.${NC}"; sleep 1 ;;
  esac
done
