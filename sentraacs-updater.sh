#!/usr/bin/env bash
set -euo pipefail

# SentraACS Host Updater Daemon (Deploy Repo Edition)
# Runs on host via systemd so replacing sentraacs-app container never aborts updates.

ROOT_DIR="${SENTRAACS_ROOT:-/opt/sentraacs}"
SCRIPT_PATH="${ROOT_DIR}/sentraacs-updater.sh"
INIT_SCRIPT_HASH="$(sha256sum "${SCRIPT_PATH}" 2>/dev/null | awk '{print $1}' || true)"
COMPOSE_FILE="${ROOT_DIR}/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"
AUTO_TUNE_SCRIPT="${ROOT_DIR}/auto-tune.sh"
UPDATER_DIR="${ROOT_DIR}/updater"
TRIGGER_FILE="${UPDATER_DIR}/trigger.json"
ACTIVE_FILE="${UPDATER_DIR}/active.json"
STATUS_FILE="${UPDATER_DIR}/status.json"
HEARTBEAT_FILE="${UPDATER_DIR}/heartbeat"
LOG_FILE="${UPDATER_DIR}/last-run.log"

mkdir -p "${UPDATER_DIR}"
chmod 775 "${UPDATER_DIR}"

get_env_val() {
  local key="$1"
  local fallback="$2"
  if [[ -f "${ENV_FILE}" ]]; then
    local val
    val="$(grep -E "^${key}=" "${ENV_FILE}" | tail -n1 | cut -d'=' -f2- | tr -d '\r' || true)"
    if [[ -n "${val}" ]]; then
      echo "${val}"
      return
    fi
  fi
  echo "${fallback}"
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

collect_existing_stack_profiles() {
  local prof_str_val="$1"
  local deploy_mode
  deploy_mode="$(get_env_val "DEPLOY_PROFILE" "local-lan")"
  if docker inspect sentraacs-freeradius >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "radius")"
  fi
  if docker inspect rustacs >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "tr069")"
  fi
  if docker inspect sentraacs-waha >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "waha")"
  fi
  if docker inspect sentraacs-accel-ppp >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "vpn-accel")"
  fi
  if docker inspect sentraacs-openvpn >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "vpn-openvpn")"
  fi
  if docker inspect sentraacs-wireguard >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "vpn-wireguard")"
  fi
  if docker inspect sentraacs-cloudflared >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "local-cloudflare")"
  fi
  if docker inspect sentraacs-relay-wg >/dev/null 2>&1; then
    prof_str_val="$(append_profile_if_missing "${prof_str_val}" "local-relay")"
  fi
  if docker inspect sentraacs-caddy >/dev/null 2>&1; then
    if [[ ",${deploy_mode}," == *",local-lan,"* ]]; then
      prof_str_val="$(append_profile_if_missing "${prof_str_val}" "local-lan")"
    else
      prof_str_val="$(append_profile_if_missing "${prof_str_val}" "public-vps")"
    fi
  fi
  echo "${prof_str_val}"
}

migrate_legacy_docker_networks_if_needed() {
  local file_str="$1"
  local prof_str="$2"
  local project=""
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
      echo "[Updater] Deteksi subnet network lama ${net_name}: ${cur_sub} -> target ${want_sub}" >>"${LOG_FILE}"
    fi
  done

  if [[ "${#mismatched[@]}" -eq 0 ]]; then
    return 0
  fi

  local mig_prof
  mig_prof="$(collect_existing_stack_profiles "${prof_str}")"
  local ext_links=()
  local cname
  for net_name in "${mismatched[@]}"; do
    while IFS= read -r cname; do
      [[ -z "${cname}" ]] && continue
      if [[ ! "${cname}" =~ ^(sentraacs-|rustacs$) ]]; then
        ext_links+=("${net_name}|${cname}")
        echo "[Updater] Melepas sementara container eksternal ${cname} dari ${net_name}..." >>"${LOG_FILE}"
        docker network disconnect "${net_name}" "${cname}" >>"${LOG_FILE}" 2>&1 || true
      fi
    done < <(docker network inspect "${net_name}" --format '{{range .Containers}}{{.Name}}{{"\n"}}{{end}}' 2>/dev/null || true)
  done

  echo "[Updater] Memigrasikan subnet network Docker SentraACS tanpa menghapus volume..." >>"${LOG_FILE}"
  # shellcheck disable=SC2086
  docker compose ${file_str} --env-file "${ENV_FILE}" ${mig_prof} stop >>"${LOG_FILE}" 2>&1 || return 1
  # shellcheck disable=SC2086
  docker compose ${file_str} --env-file "${ENV_FILE}" ${mig_prof} rm -f >>"${LOG_FILE}" 2>&1 || return 1

  for net_name in "${mismatched[@]}"; do
    docker network rm "${net_name}" >>"${LOG_FILE}" 2>&1 || return 1
  done

  # shellcheck disable=SC2086
  docker compose ${file_str} --env-file "${ENV_FILE}" ${mig_prof} up -d >>"${LOG_FILE}" 2>&1 || return 1

  local entry
  for entry in "${ext_links[@]:-}"; do
    [[ -z "${entry}" ]] && continue
    net_name="${entry%%|*}"
    cname="${entry#*|}"
    docker network connect "${net_name}" "${cname}" >>"${LOG_FILE}" 2>&1 || true
  done
  return 0
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/}"
  s="${s//$'\t'/\\t}"
  printf '%s' "${s}"
}

write_status() {
  local state="$1"
  local trigger_id="$2"
  local from_ver="$3"
  local target_ver="$4"
  local source="$5"
  local msg="$6"
  local started_at="$7"
  local finished_at="${8:-}"
  local logs_tail=""
  if [[ -f "${LOG_FILE}" && "${state}" == "failed" ]]; then
    logs_tail="$(tail -n 25 "${LOG_FILE}" 2>/dev/null || true)"
  fi

  local now
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  [[ -z "${started_at}" ]] && started_at="${now}"

  local tmp="${STATUS_FILE}.tmp"
  cat > "${tmp}" <<EOF
{
  "state": "$(json_escape "${state}")",
  "trigger_id": "$(json_escape "${trigger_id}")",
  "from_version": "$(json_escape "${from_ver}")",
  "target_version": "$(json_escape "${target_ver}")",
  "source": "$(json_escape "${source}")",
  "message": "$(json_escape "${msg}")",
  "logs": "$(json_escape "${logs_tail}")",
  "started_at": "$(json_escape "${started_at}")",
  "finished_at": "$(json_escape "${finished_at}")",
  "updated_at": "${now}"
}
EOF
  chmod 664 "${tmp}" 2>/dev/null || true
  mv -f "${tmp}" "${STATUS_FILE}"
}

read_trigger_field() {
  local file="$1"
  local field="$2"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$file" "$field" <<'PY'
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        print(json.load(f).get(sys.argv[2], ""))
except Exception:
    print("")
PY
    return
  fi
  grep -oE "\"${field}\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$file" 2>/dev/null | head -n1 | sed -E 's/.*"([^"]*)"$/\1/' || true
}

sync_deploy_files() {
  cd "${ROOT_DIR}"
  if [[ -d "${ROOT_DIR}/.git" ]] && command -v git >/dev/null 2>&1; then
    git -C "${ROOT_DIR}" pull --ff-only >>"${LOG_FILE}" 2>&1 || true
    return
  fi
  local tmp_compose="${ROOT_DIR}/docker-compose.yml.tmp"
  if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/docker-compose.yml" -o "${tmp_compose}" 2>>"${LOG_FILE}" && [[ -s "${tmp_compose}" ]]; then
    mv -f "${tmp_compose}" "${COMPOSE_FILE}"
  else
    rm -f "${tmp_compose}"
  fi
  local tmp_lan="${ROOT_DIR}/docker-compose.lan-cwmp.yml.tmp"
  if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/docker-compose.lan-cwmp.yml" -o "${tmp_lan}" 2>>"${LOG_FILE}" && [[ -s "${tmp_lan}" ]]; then
    mv -f "${tmp_lan}" "${ROOT_DIR}/docker-compose.lan-cwmp.yml"
  else
    rm -f "${tmp_lan}"
  fi
  local tmp_cli="${ROOT_DIR}/sentra-cli.sh.tmp"
  if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/sentra-cli.sh" -o "${tmp_cli}" 2>>"${LOG_FILE}" && [[ -s "${tmp_cli}" ]] && bash -n "${tmp_cli}" 2>>"${LOG_FILE}"; then
    chmod +x "${tmp_cli}" 2>/dev/null || true
    mv -f "${tmp_cli}" "${ROOT_DIR}/sentra-cli.sh"
  else
    rm -f "${tmp_cli}"
  fi
  local tmp_updater="${SCRIPT_PATH}.tmp"
  if curl -fsSL --max-time 15 "https://raw.githubusercontent.com/sentraacs/deploy/main/sentraacs-updater.sh" -o "${tmp_updater}" 2>>"${LOG_FILE}" && [[ -s "${tmp_updater}" ]] && bash -n "${tmp_updater}" 2>>"${LOG_FILE}"; then
    chmod +x "${tmp_updater}" 2>/dev/null || true
    mv -f "${tmp_updater}" "${SCRIPT_PATH}"
  else
    rm -f "${tmp_updater}"
  fi
}

append_profile_if_missing() {
  local prof_str_val="$1"
  local profile_name="$2"
  if [[ " ${prof_str_val} " != *"--profile ${profile_name} "* ]]; then
    prof_str_val="${prof_str_val} --profile ${profile_name}"
  fi
  echo "${prof_str_val}"
}

execute_update() {
  local tid target_ver source started_at from_ver prof_str
  tid="$(read_trigger_field "${ACTIVE_FILE}" "id")"
  target_ver="$(read_trigger_field "${ACTIVE_FILE}" "target_version")"
  source="$(read_trigger_field "${ACTIVE_FILE}" "source")"
  started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  from_ver="$(docker exec sentraacs-app sh -c 'echo "${APP_VERSION:-unknown}"' 2>/dev/null || echo "unknown")"

  local prof_override
  prof_override="$(get_env_val "UPDATER_COMPOSE_PROFILES" "")"
  if [[ -n "${prof_override}" ]]; then
    local args=()
    for p in ${prof_override}; do
      args+=(--profile "${p}")
    done
    prof_str="${args[*]}"
  else
    prof_str="$(build_profile_args)"
  fi

  local tag="latest"
  if [[ -n "${target_ver}" && "${target_ver}" != "latest" ]]; then
    tag="v${target_ver#v}"
  fi

  write_status "pulling" "${tid}" "${from_ver}" "${target_ver}" "${source}" "Mengunduh image SentraACS ${tag}..." "${started_at}" ""

  cd "${ROOT_DIR}"
  set_env_val "SENTRAACS_VERSION" "${tag}"

  local pull_targets=("sentraacs-app")
  local update_targets=("sentraacs-app")
  if [[ " ${prof_str} " == *"--profile tr069 "* ]] || docker inspect rustacs >/dev/null 2>&1; then
    prof_str="$(append_profile_if_missing "${prof_str}" "tr069")"
    pull_targets+=("rustacs")
    update_targets+=("rustacs")
  fi
  if [[ " ${prof_str} " == *"--profile radius "* ]] || docker inspect sentraacs-freeradius >/dev/null 2>&1; then
    prof_str="$(append_profile_if_missing "${prof_str}" "radius")"
    pull_targets+=("freeradius")
    update_targets+=("freeradius")
  fi
  if [[ " ${prof_str} " == *"--profile vpn-accel "* ]] || docker inspect sentraacs-accel-ppp >/dev/null 2>&1; then
    prof_str="$(append_profile_if_missing "${prof_str}" "vpn-accel")"
    pull_targets+=("accel-ppp")
    update_targets+=("accel-ppp")
  fi
  if [[ " ${prof_str} " == *"--profile vpn-openvpn "* ]] || docker inspect sentraacs-openvpn >/dev/null 2>&1; then
    prof_str="$(append_profile_if_missing "${prof_str}" "vpn-openvpn")"
    pull_targets+=("openvpn")
    update_targets+=("openvpn")
  fi

  local file_str pull_ok=0
  file_str="$(compose_file_args)"
  # shellcheck disable=SC2086
  if docker compose ${file_str} --env-file "${ENV_FILE}" ${prof_str} pull --ignore-buildable "${pull_targets[@]}" >>"${LOG_FILE}" 2>&1; then
    pull_ok=1
  elif [[ "${tag}" != "latest" ]]; then
    echo "[Updater] Tag ${tag} belum tersedia, mencoba latest..." >>"${LOG_FILE}"
    set_env_val "SENTRAACS_VERSION" "latest"
    # shellcheck disable=SC2086
    if docker compose ${file_str} --env-file "${ENV_FILE}" ${prof_str} pull --ignore-buildable "${pull_targets[@]}" >>"${LOG_FILE}" 2>&1; then
      pull_ok=1
    fi
  fi

  local update_ok=0
  if [[ "${pull_ok}" -eq 1 ]]; then
    write_status "restarting" "${tid}" "${from_ver}" "${target_ver}" "${source}" "Memeriksa migrasi subnet & me-restart container (${update_targets[*]})..." "${started_at}" ""
    if migrate_legacy_docker_networks_if_needed "${file_str}" "${prof_str}"; then
      # shellcheck disable=SC2086
      if docker compose ${file_str} --env-file "${ENV_FILE}" ${prof_str} up -d --no-deps "${update_targets[@]}" >>"${LOG_FILE}" 2>&1; then
        update_ok=1
      fi
    fi
  fi

  if [[ "${update_ok}" -ne 1 ]]; then
    local fin
    fin="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    write_status "failed" "${tid}" "${from_ver}" "${target_ver}" "${source}" "Gagal mengunduh/menjalankan container sentraacs-app. Lihat log." "${started_at}" "${fin}"
    rm -f "${ACTIVE_FILE}"
    return
  fi

  write_status "verifying" "${tid}" "${from_ver}" "${target_ver}" "${source}" "Memverifikasi kesehatan container sentraacs-app..." "${started_at}" ""

  local healthy=0
  for _ in $(seq 1 45); do
    local st
    st="$(docker inspect --format '{{.State.Health.Status}}' sentraacs-app 2>/dev/null || echo "starting")"
    if [[ "${st}" == "healthy" ]]; then
      healthy=1
      break
    fi
    sleep 2
  done

  local fin
  fin="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  if [[ "${healthy}" -eq 1 ]]; then
    docker builder prune -f --filter "until=24h" >/dev/null 2>&1 || true
    write_status "success" "${tid}" "${from_ver}" "${target_ver}" "${source}" "Pembaruan ke v${target_ver} selesai dan container sehat." "${started_at}" "${fin}"
  else
    docker logs --tail 25 sentraacs-app >>"${LOG_FILE}" 2>&1 || true
    write_status "failed" "${tid}" "${from_ver}" "${target_ver}" "${source}" "Container sentraacs-app belum sehat setelah 90 detik." "${started_at}" "${fin}"
  fi

  rm -f "${ACTIVE_FILE}"
}

echo "[sentraacs-updater] Watching ${UPDATER_DIR}"
if [[ -f "${AUTO_TUNE_SCRIPT}" ]]; then
  echo "[sentraacs-updater] Checking hardware profile on startup..."
  bash "${AUTO_TUNE_SCRIPT}" --env-file "${ENV_FILE}" --if-changed --apply || true
fi
while true; do
  date +%s > "${HEARTBEAT_FILE}.tmp"
  chmod 664 "${HEARTBEAT_FILE}.tmp" 2>/dev/null || true
  mv -f "${HEARTBEAT_FILE}.tmp" "${HEARTBEAT_FILE}"

  if [[ -f "${TRIGGER_FILE}" || -f "${ACTIVE_FILE}" ]]; then
    if [[ -f "${TRIGGER_FILE}" && ! -f "${ACTIVE_FILE}" ]]; then
      mv -f "${TRIGGER_FILE}" "${ACTIVE_FILE}"
      : > "${LOG_FILE}"
    fi
    if [[ "${SENTRAACS_UPDATER_RELOADED:-0}" != "1" ]]; then
      sync_deploy_files
      if [[ -n "${INIT_SCRIPT_HASH}" && -f "${SCRIPT_PATH}" ]]; then
        cur_hash="$(sha256sum "${SCRIPT_PATH}" 2>/dev/null | awk '{print $1}' || true)"
        if [[ -n "${cur_hash}" && "${cur_hash}" != "${INIT_SCRIPT_HASH}" ]]; then
          echo "[sentraacs-updater] Script updated on disk, reloading daemon before pull..."
          SENTRAACS_UPDATER_RELOADED=1 exec /usr/bin/env bash "${SCRIPT_PATH}"
        fi
      fi
    fi
    execute_update || true
    SENTRAACS_UPDATER_RELOADED=0
  fi

  sleep 5
done

