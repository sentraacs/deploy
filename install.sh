#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# SentraACS Public Stack Installer (Prebuilt GHCR Images)
# Supports: public-vps, local-lan, local-cloudflare, local-relay
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
EXAMPLE_FILE="${ROOT_DIR}/.env.example"

echo "============================================================"
echo "  SentraACS Platform Installer (GenieACS 1.2.16 + FreeRADIUS)"
echo "============================================================"

if ! command -v docker >/dev/null 2>&1; then
  echo "[ERROR] Docker belum terpasang. Instal terlebih dahulu:"
  echo "  curl -fsSL https://get.docker.com | sh"
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "[ERROR] Docker Compose v2 plugin tidak ditemukan. Pasang paket docker-compose-plugin."
  exit 1
fi

gen_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 24
  else
    head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n'
  fi
}

if [[ ! -f "${ENV_FILE}" ]]; then
  cp "${EXAMPLE_FILE}" "${ENV_FILE}"
  echo "[INFO] Membuat ${ENV_FILE} dengan secret acak yang aman..."

  JWT_RAND="$(gen_secret)"
  AES_RAND="$(gen_secret)"
  PG_RAND="$(gen_secret | cut -c1-24)"
  RAD_RAND="$(gen_secret | cut -c1-24)"
  EXT_RAND="$(gen_secret | cut -c1-24)"
  RAD_SEC_RAND="$(gen_secret | cut -c1-24)"
  WAHA_RAND="$(gen_secret | cut -c1-24)"

  sed -i \
    -e "s|^DEFAULT_THEME=.*|DEFAULT_THEME=dropx-admin|" \
    -e "s|^JWT_SECRET=.*|JWT_SECRET=${JWT_RAND}|" \
    -e "s|^ENCRYPTION_KEY=.*|ENCRYPTION_KEY=${AES_RAND}|" \
    -e "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${PG_RAND}|" \
    -e "s|^RADIUS_DB_PASSWORD=.*|RADIUS_DB_PASSWORD=${RAD_RAND}|" \
    -e "s|^GENIEACS_EXT_SECRET=.*|GENIEACS_EXT_SECRET=${EXT_RAND}|" \
    -e "s|^RADIUS_DEFAULT_SECRET=.*|RADIUS_DEFAULT_SECRET=${RAD_SEC_RAND}|" \
    -e "s|^WAHA_API_KEY=.*|WAHA_API_KEY=${WAHA_RAND}|" \
    "${ENV_FILE}"

  chmod 600 "${ENV_FILE}"
  echo "[OK] File .env baru berhasil dikonfigurasi."
else
  echo "[INFO] Menggunakan konfigurasi ${ENV_FILE} yang sudah ada."
fi

echo ""
echo "Pilih mode deployment:"
echo "  1) VPS Public + Caddy HTTP/HTTPS  (profile: public-vps)"
echo "  2) Server Lokal LAN               (profile: local-lan)"
echo "  3) Server Lokal Cloudflare Tunnel (profile: local-cloudflare)"
echo "  4) Server Lokal WireGuard Relay   (profile: local-relay)"
read -r -p "Masukkan pilihan [1-4] (default 1): " MODE_CHOICE
MODE_CHOICE="${MODE_CHOICE:-1}"

case "${MODE_CHOICE}" in
  1)
    PROFILE="public-vps"
    read -r -p "Domain aplikasi (kosongkan atau ':80' jika akses via IP): " DOMAIN_VAL
    if [[ -n "${DOMAIN_VAL}" ]]; then
      sed -i "s|^APP_DOMAIN=.*|APP_DOMAIN=${DOMAIN_VAL}|" "${ENV_FILE}"
    fi
    ;;
  2)
    PROFILE="local-lan"
    ;;
  3)
    PROFILE="local-cloudflare"
    CURRENT_CF="$(grep -E '^CLOUDFLARE_TUNNEL_TOKEN=' "${ENV_FILE}" | cut -d'=' -f2- || true)"
    if [[ -z "${CURRENT_CF}" ]]; then
      read -r -p "Masukkan CLOUDFLARE_TUNNEL_TOKEN: " CF_TOKEN
      if [[ -n "${CF_TOKEN}" ]]; then
        sed -i "s|^CLOUDFLARE_TUNNEL_TOKEN=.*|CLOUDFLARE_TUNNEL_TOKEN=${CF_TOKEN}|" "${ENV_FILE}"
      fi
    fi
    ;;
  4)
    PROFILE="local-relay"
    ;;
  *)
    echo "[ERROR] Pilihan tidak valid."
    exit 1
    ;;
esac

echo ""
echo "[INFO] Mengunduh image & menjalankan stack SentraACS (profile: ${PROFILE}, radius)..."
cd "${ROOT_DIR}"
docker compose --env-file "${ENV_FILE}" --profile "${PROFILE}" --profile radius pull
docker compose --env-file "${ENV_FILE}" --profile "${PROFILE}" --profile radius up -d

echo "[INFO] Menunggu sentraacs-app sehat..."
for i in $(seq 1 40); do
  if docker exec sentraacs-app curl -fsS http://127.0.0.1:8080/api/v1/health >/dev/null 2>&1; then
    echo ""
    echo "============================================================"
    echo "  SentraACS berhasil dijalankan!"
    echo "  Profil aktif : ${PROFILE} + radius"
    echo "  Konfigurasi  : ${ENV_FILE}"
    echo "============================================================"
    exit 0
  fi
  sleep 3
done

echo "[WARN] Stack sudah berjalan, cek status: docker compose ps"
