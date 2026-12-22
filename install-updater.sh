#!/usr/bin/env bash
set -euo pipefail

# Installs and enables the SentraACS Host Updater systemd daemon on client/deploy servers.
ROOT_DIR="${SENTRAACS_ROOT:-/opt/sentraacs}"
SCRIPT_PATH="${ROOT_DIR}/sentraacs-updater.sh"
UPDATER_DIR="${ROOT_DIR}/updater"
UNIT_PATH="/etc/systemd/system/sentraacs-updater.service"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Harap jalankan sebagai root (sudo bash $0)"
  exit 1
fi

if [[ ! -f "${SCRIPT_PATH}" ]]; then
  echo "[INFO] Mengunduh sentraacs-updater.sh ke ${SCRIPT_PATH}..."
  mkdir -p "${ROOT_DIR}"
  if ! curl -fsSL "https://raw.githubusercontent.com/sentraacs/deploy/main/sentraacs-updater.sh" -o "${SCRIPT_PATH}"; then
    echo "[ERROR] Gagal mengunduh ${SCRIPT_PATH}."
    exit 1
  fi
fi

mkdir -p "${UPDATER_DIR}"
chown -R 100:101 "${UPDATER_DIR}" 2>/dev/null || true
chmod 775 "${UPDATER_DIR}"
chmod +x "${SCRIPT_PATH}"

cat > "${UNIT_PATH}" <<EOF
[Unit]
Description=SentraACS One-Click Host Updater Daemon
After=docker.service network-online.target
Requires=docker.service

[Service]
Type=simple
Environment=SENTRAACS_ROOT=${ROOT_DIR}
ExecStart=/usr/bin/env bash ${SCRIPT_PATH}
Restart=always
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now sentraacs-updater.service
echo "[OK] sentraacs-updater.service aktif untuk CLI dan Website One-Click Update."

