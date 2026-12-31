#!/usr/bin/env bash
set -euo pipefail

# SentraACS Hardware Auto-Tuner
# Detects host RAM, CPU cores, disk type (SSD/HDD), and swap status, then writes
# safe resource limits into the managed block of .env. Never creates swap automatically.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
if [[ -n "${SENTRAACS_ROOT:-}" ]]; then
  ROOT_DIR="${SENTRAACS_ROOT}"
elif [[ -f "${SCRIPT_DIR}/docker-compose.yml" ]]; then
  ROOT_DIR="${SCRIPT_DIR}"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
ENV_FILE="${ROOT_DIR}/.env"
DRY_RUN=0
IF_CHANGED=0
APPLY=0
FORCE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)
      ENV_FILE="${2:-}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --if-changed)
      IF_CHANGED=1
      shift
      ;;
    --apply)
      APPLY=1
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    -h|--help)
      echo "Usage: auto-tune.sh [--env-file PATH] [--dry-run] [--if-changed] [--apply] [--force]"
      exit 0
      ;;
    *)
      echo "[auto-tune] Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

get_env_val() {
  local key="$1"
  local fallback="${2:-}"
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

detect_mem_kb() {
  awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo "0"
}

detect_swap_kb() {
  awk '/^SwapTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo "0"
}

detect_cpu_cores() {
  local c=""
  if command -v nproc >/dev/null 2>&1; then
    c="$(nproc 2>/dev/null || true)"
  fi
  if [[ -z "${c}" || ! "${c}" =~ ^[0-9]+$ || "${c}" -lt 1 ]]; then
    c="$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo "1")"
  fi
  if [[ ! "${c}" =~ ^[0-9]+$ || "${c}" -lt 1 ]]; then
    c=1
  fi
  echo "${c}"
}

detect_disk_type() {
  local saw_ssd=0
  local saw_hdd=0
  local rot_file dev_name rot
  for rot_file in /sys/block/*/queue/rotational; do
    [[ -r "${rot_file}" ]] || continue
    dev_name="$(basename "$(dirname "$(dirname "${rot_file}")")")"
    case "${dev_name}" in
      loop*|ram*|sr*|fd*|dm-*) continue ;;
    esac
    rot="$(tr -d '[:space:]' < "${rot_file}" 2>/dev/null || true)"
    if [[ "${rot}" == "0" ]]; then
      saw_ssd=1
    elif [[ "${rot}" == "1" ]]; then
      saw_hdd=1
    fi
  done
  if [[ "${saw_ssd}" -eq 1 ]]; then
    echo "ssd"
  elif [[ "${saw_hdd}" -eq 1 ]]; then
    echo "hdd"
  else
    echo "ssd"
  fi
}

MEM_TOTAL_KB="$(detect_mem_kb)"
SWAP_TOTAL_KB="$(detect_swap_kb)"
MEM_TOTAL_MB=$(( MEM_TOTAL_KB / 1024 ))
SWAP_TOTAL_MB=$(( SWAP_TOTAL_KB / 1024 ))
CPU_CORES="$(detect_cpu_cores)"
DISK_TYPE="$(detect_disk_type)"
HW_FP="${CPU_CORES}c-${MEM_TOTAL_MB}m-${DISK_TYPE}"

if [[ "${MEM_TOTAL_MB}" -le 0 ]]; then
  echo "[auto-tune] Gagal membaca MemTotal dari /proc/meminfo." >&2
  exit 1
fi

AUTO_TUNE_ENABLED="$(get_env_val "AUTO_TUNE" "true")"
AUTO_TUNE_ENABLED_LOWER="$(echo "${AUTO_TUNE_ENABLED}" | tr '[:upper:]' '[:lower:]')"
if [[ "${AUTO_TUNE_ENABLED_LOWER}" == "false" && "${FORCE}" -ne 1 && "${DRY_RUN}" -ne 1 ]]; then
  echo "[auto-tune] AUTO_TUNE=false pada ${ENV_FILE}; melewati penyesuaian otomatis."
  exit 0
fi

PREV_HW="$(get_env_val "AUTO_TUNE_HW" "")"
if [[ "${IF_CHANGED}" -eq 1 && "${FORCE}" -ne 1 && "${PREV_HW}" == "${HW_FP}" ]]; then
  echo "[auto-tune] Spesifikasi tidak berubah (${HW_FP}); tidak ada perubahan."
  exit 0
fi

if [[ "${MEM_TOTAL_MB}" -le 2560 ]]; then
  PROFILE="micro"
  PG_MEM_LIMIT="384m"; PG_SHM_SIZE="128m"; PG_SHARED_BUFFERS="96MB"; PG_EFFECTIVE_CACHE_SIZE="256MB"
  PG_WORK_MEM="4MB"; PG_MAINTENANCE_WORK_MEM="48MB"; PG_WAL_BUFFERS="4MB"; PG_MAX_CONNECTIONS=80
  APP_MEM_LIMIT="384m"; APP_GOMEMLIMIT="300MiB"; DB_MAX_CONNS=15
  RUSTACS_MEM_LIMIT="192m"; RUSTACS_CACHE_KB=4000; RUSTACS_DEFAULT_INFORM_INTERVAL=300
  RADIUS_MEM_LIMIT="192m"; RADIUS_MAX_SERVERS=16
  WAHA_MEM_LIMIT="384m"; WAHA_NODE_HEAP_MB=256
elif [[ "${MEM_TOTAL_MB}" -le 5120 ]]; then
  PROFILE="small"
  PG_MEM_LIMIT="768m"; PG_SHM_SIZE="256m"; PG_SHARED_BUFFERS="256MB"; PG_EFFECTIVE_CACHE_SIZE="768MB"
  PG_WORK_MEM="4MB"; PG_MAINTENANCE_WORK_MEM="64MB"; PG_WAL_BUFFERS="8MB"; PG_MAX_CONNECTIONS=120
  APP_MEM_LIMIT="640m"; APP_GOMEMLIMIT="512MiB"; DB_MAX_CONNS=25
  RUSTACS_MEM_LIMIT="320m"; RUSTACS_CACHE_KB=16000; RUSTACS_DEFAULT_INFORM_INTERVAL=300
  RADIUS_MEM_LIMIT="320m"; RADIUS_MAX_SERVERS=32
  WAHA_MEM_LIMIT="512m"; WAHA_NODE_HEAP_MB=384
elif [[ "${MEM_TOTAL_MB}" -le 10240 ]]; then
  PROFILE="medium"
  PG_MEM_LIMIT="2048m"; PG_SHM_SIZE="512m"; PG_SHARED_BUFFERS="768MB"; PG_EFFECTIVE_CACHE_SIZE="2048MB"
  PG_WORK_MEM="8MB"; PG_MAINTENANCE_WORK_MEM="192MB"; PG_WAL_BUFFERS="16MB"; PG_MAX_CONNECTIONS=200
  APP_MEM_LIMIT="1024m"; APP_GOMEMLIMIT="820MiB"; DB_MAX_CONNS=40
  RUSTACS_MEM_LIMIT="512m"; RUSTACS_CACHE_KB=64000; RUSTACS_DEFAULT_INFORM_INTERVAL=300
  RADIUS_MEM_LIMIT="512m"; RADIUS_MAX_SERVERS=64
  WAHA_MEM_LIMIT="768m"; WAHA_NODE_HEAP_MB=512
elif [[ "${MEM_TOTAL_MB}" -le 20480 ]]; then
  PROFILE="large"
  PG_MEM_LIMIT="4096m"; PG_SHM_SIZE="1024m"; PG_SHARED_BUFFERS="1536MB"; PG_EFFECTIVE_CACHE_SIZE="4096MB"
  PG_WORK_MEM="12MB"; PG_MAINTENANCE_WORK_MEM="384MB"; PG_WAL_BUFFERS="16MB"; PG_MAX_CONNECTIONS=300
  APP_MEM_LIMIT="2048m"; APP_GOMEMLIMIT="1650MiB"; DB_MAX_CONNS=60
  RUSTACS_MEM_LIMIT="1024m"; RUSTACS_CACHE_KB=128000; RUSTACS_DEFAULT_INFORM_INTERVAL=300
  RADIUS_MEM_LIMIT="1024m"; RADIUS_MAX_SERVERS=96
  WAHA_MEM_LIMIT="1024m"; WAHA_NODE_HEAP_MB=768
else
  PROFILE="xlarge"
  PG_MEM_LIMIT="8192m"; PG_SHM_SIZE="2048m"; PG_SHARED_BUFFERS="3072MB"; PG_EFFECTIVE_CACHE_SIZE="8192MB"
  PG_WORK_MEM="16MB"; PG_MAINTENANCE_WORK_MEM="512MB"; PG_WAL_BUFFERS="32MB"; PG_MAX_CONNECTIONS=400
  APP_MEM_LIMIT="3072m"; APP_GOMEMLIMIT="2500MiB"; DB_MAX_CONNS=80
  RUSTACS_MEM_LIMIT="2048m"; RUSTACS_CACHE_KB=256000; RUSTACS_DEFAULT_INFORM_INTERVAL=300
  RADIUS_MEM_LIMIT="1536m"; RADIUS_MAX_SERVERS=128
  WAHA_MEM_LIMIT="1024m"; WAHA_NODE_HEAP_MB=768
fi

# Cap concurrency by CPU core count to avoid excessive context switching on high-RAM/low-CPU VPS plans.
MAX_RADIUS_BY_CPU=$(( CPU_CORES * 16 ))
if [[ "${MAX_RADIUS_BY_CPU}" -lt 16 ]]; then
  MAX_RADIUS_BY_CPU=16
fi
if [[ "${RADIUS_MAX_SERVERS}" -gt "${MAX_RADIUS_BY_CPU}" ]]; then
  RADIUS_MAX_SERVERS="${MAX_RADIUS_BY_CPU}"
fi

MAX_DB_BY_CPU=$(( CPU_CORES * 12 ))
if [[ "${MAX_DB_BY_CPU}" -lt 15 ]]; then
  MAX_DB_BY_CPU=15
fi
if [[ "${DB_MAX_CONNS}" -gt "${MAX_DB_BY_CPU}" ]]; then
  DB_MAX_CONNS="${MAX_DB_BY_CPU}"
fi

MIN_PG_CONN=$(( DB_MAX_CONNS + RADIUS_MAX_SERVERS + 30 ))
if [[ "${PG_MAX_CONNECTIONS}" -lt "${MIN_PG_CONN}" ]]; then
  PG_MAX_CONNECTIONS="${MIN_PG_CONN}"
fi

if [[ "${DISK_TYPE}" == "hdd" ]]; then
  PG_RANDOM_PAGE_COST="4.0"
  PG_EFFECTIVE_IO_CONCURRENCY="2"
else
  PG_RANDOM_PAGE_COST="1.1"
  PG_EFFECTIVE_IO_CONCURRENCY="200"
fi

echo "============================================================"
echo "  SentraACS Auto-Tune Summary"
echo "============================================================"
echo "  Hardware     : ${CPU_CORES} vCPU | ${MEM_TOTAL_MB} MB RAM | Swap ${SWAP_TOTAL_MB} MB | Disk ${DISK_TYPE}"
echo "  Fingerprint  : ${HW_FP}"
echo "  Profile      : ${PROFILE}"
echo "  PostgreSQL   : mem=${PG_MEM_LIMIT} shm=${PG_SHM_SIZE} shared_buffers=${PG_SHARED_BUFFERS} effective_cache=${PG_EFFECTIVE_CACHE_SIZE} work_mem=${PG_WORK_MEM} maint=${PG_MAINTENANCE_WORK_MEM} max_conn=${PG_MAX_CONNECTIONS}"
echo "  Go App       : mem=${APP_MEM_LIMIT} GOMEMLIMIT=${APP_GOMEMLIMIT} DB_MAX_CONNS=${DB_MAX_CONNS}"
echo "  RustACS      : mem=${RUSTACS_MEM_LIMIT} cache_kb=${RUSTACS_CACHE_KB} inform=${RUSTACS_DEFAULT_INFORM_INTERVAL}s"
echo "  FreeRADIUS   : mem=${RADIUS_MEM_LIMIT} max_servers=${RADIUS_MAX_SERVERS}"
echo "  WAHA         : mem=${WAHA_MEM_LIMIT} node_heap=${WAHA_NODE_HEAP_MB}MB"
echo "============================================================"

if [[ "${SWAP_TOTAL_MB}" -eq 0 && "${MEM_TOTAL_MB}" -le 10240 ]]; then
  SUGGEST_SWAP="4G"
  if [[ "${MEM_TOTAL_MB}" -le 5120 ]]; then
    SUGGEST_SWAP="2G"
  fi
  echo "[WARN] Swap memory belum aktif (0 MB). Disarankan menambahkan swap ${SUGGEST_SWAP} untuk mencegah OOM saat lonjakan traffic:"
  echo "  sudo fallocate -l ${SUGGEST_SWAP} /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile && echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab"
fi

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[auto-tune] Dry-run selesai; file .env dan container tidak diubah."
  exit 0
fi

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "[auto-tune] File .env tidak ditemukan di ${ENV_FILE}; melewati penulisan." >&2
  exit 1
fi

BLOCK_START="# >>> SENTRAACS AUTO-TUNE >>>"
BLOCK_END="# <<< SENTRAACS AUTO-TUNE <<<"

MANAGED_BLOCK="$(cat <<EOF
${BLOCK_START}
AUTO_TUNE=true
AUTO_TUNE_HW=${HW_FP}
TUNING_PROFILE=${PROFILE}
PG_MEM_LIMIT=${PG_MEM_LIMIT}
PG_SHM_SIZE=${PG_SHM_SIZE}
PG_SHARED_BUFFERS=${PG_SHARED_BUFFERS}
PG_EFFECTIVE_CACHE_SIZE=${PG_EFFECTIVE_CACHE_SIZE}
PG_WORK_MEM=${PG_WORK_MEM}
PG_MAINTENANCE_WORK_MEM=${PG_MAINTENANCE_WORK_MEM}
PG_WAL_BUFFERS=${PG_WAL_BUFFERS}
PG_MAX_CONNECTIONS=${PG_MAX_CONNECTIONS}
PG_RANDOM_PAGE_COST=${PG_RANDOM_PAGE_COST}
PG_EFFECTIVE_IO_CONCURRENCY=${PG_EFFECTIVE_IO_CONCURRENCY}
APP_MEM_LIMIT=${APP_MEM_LIMIT}
APP_GOMEMLIMIT=${APP_GOMEMLIMIT}
DB_MAX_CONNS=${DB_MAX_CONNS}
RUSTACS_MEM_LIMIT=${RUSTACS_MEM_LIMIT}
RUSTACS_CACHE_KB=${RUSTACS_CACHE_KB}
RUSTACS_DEFAULT_INFORM_INTERVAL=${RUSTACS_DEFAULT_INFORM_INTERVAL}
RADIUS_MEM_LIMIT=${RADIUS_MEM_LIMIT}
RADIUS_MAX_SERVERS=${RADIUS_MAX_SERVERS}
WAHA_MEM_LIMIT=${WAHA_MEM_LIMIT}
WAHA_NODE_HEAP_MB=${WAHA_NODE_HEAP_MB}
${BLOCK_END}
EOF
)"

TMP_ENV="$(mktemp "${ENV_FILE}.tmp.XXXXXX")"
trap 'rm -f "${TMP_ENV}"' EXIT

awk -v s="${BLOCK_START}" -v e="${BLOCK_END}" '
  $0 == s { skip=1; next }
  $0 == e { skip=0; next }
  !skip && $0 !~ /^(AUTO_TUNE|AUTO_TUNE_HW|TUNING_PROFILE|PG_MEM_LIMIT|PG_SHM_SIZE|PG_SHARED_BUFFERS|PG_EFFECTIVE_CACHE_SIZE|PG_WORK_MEM|PG_MAINTENANCE_WORK_MEM|PG_WAL_BUFFERS|PG_MAX_CONNECTIONS|PG_RANDOM_PAGE_COST|PG_EFFECTIVE_IO_CONCURRENCY|APP_MEM_LIMIT|APP_GOMEMLIMIT|DB_MAX_CONNS|RUSTACS_MEM_LIMIT|RUSTACS_CACHE_KB|RUSTACS_DEFAULT_INFORM_INTERVAL|RADIUS_MEM_LIMIT|RADIUS_MAX_SERVERS|WAHA_MEM_LIMIT|WAHA_NODE_HEAP_MB)=/ {
    print
  }
' "${ENV_FILE}" > "${TMP_ENV}"

{
  cat "${TMP_ENV}"
  echo ""
  echo "${MANAGED_BLOCK}"
} > "${TMP_ENV}.final"

mv -f "${TMP_ENV}.final" "${ENV_FILE}"
chmod 600 "${ENV_FILE}"
echo "[OK] Profil '${PROFILE}' (${HW_FP}) ditulis ke ${ENV_FILE}."

if [[ "${APPLY}" -eq 1 ]]; then
  if ! command -v docker >/dev/null 2>&1; then
    echo "[auto-tune] Docker tidak ditemukan; lewati --apply."
    exit 0
  fi
  COMPOSE_DIR="${ROOT_DIR}/deploy"
  if [[ ! -f "${COMPOSE_DIR}/docker-compose.yml" && -f "${ROOT_DIR}/docker-compose.yml" ]]; then
    COMPOSE_DIR="${ROOT_DIR}"
  fi
  if [[ ! -f "${COMPOSE_DIR}/docker-compose.yml" ]]; then
    echo "[auto-tune] docker-compose.yml tidak ditemukan; lewati --apply."
    exit 0
  fi

  COMPOSE_FILES=(-f "${COMPOSE_DIR}/docker-compose.yml")
  DEPLOY_PROF="$(get_env_val "DEPLOY_PROFILE" "")"
  if [[ ",${DEPLOY_PROF}," == *",local-lan,"* && -f "${COMPOSE_DIR}/docker-compose.lan-cwmp.yml" ]]; then
    COMPOSE_FILES+=(-f "${COMPOSE_DIR}/docker-compose.lan-cwmp.yml")
  fi

  RUNNING_SVCS=()
  PROFILE_ARGS=()
  add_profile_once() {
    local target="$1"
    local existing
    for existing in "${PROFILE_ARGS[@]:-}"; do
      [[ "${existing}" == "${target}" ]] && return
    done
    PROFILE_ARGS+=("--profile" "${target}")
  }

  # Only recreate services that read auto-tune parameters so Caddy and VPN tunnels stay up.
  for pair in \
    "postgres:sentraacs-postgres" \
    "sentraacs-app:sentraacs-app" \
    "rustacs:rustacs" \
    "freeradius:sentraacs-freeradius" \
    "waha:sentraacs-waha"; do
    svc="${pair%%:*}"
    cname="${pair##*:}"
    if docker inspect --format '{{.State.Running}}' "${cname}" 2>/dev/null | grep -q '^true$'; then
      RUNNING_SVCS+=("${svc}")
      case "${svc}" in
        freeradius) add_profile_once "radius" ;;
        rustacs) add_profile_once "tr069" ;;
        waha) add_profile_once "waha" ;;
      esac
    fi
  done

  if [[ "${#RUNNING_SVCS[@]}" -gt 0 ]]; then
    echo "[auto-tune] Menerapkan profil ke container aktif: ${RUNNING_SVCS[*]}"
    cd "${COMPOSE_DIR}"
    docker compose "${COMPOSE_FILES[@]}" --env-file "${ENV_FILE}" "${PROFILE_ARGS[@]}" up -d --no-deps "${RUNNING_SVCS[@]}"
    echo "[OK] Container aktif telah disesuaikan ke profil '${PROFILE}'."
  else
    echo "[auto-tune] Belum ada container SentraACS aktif untuk di-recreate."
  fi
fi
