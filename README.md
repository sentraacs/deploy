# SentraACS — Public Deployment Stack

Repositori ini berisi paket instalasi resmi **SentraACS Platform** menggunakan Docker Compose dan image siap pakai (`ghcr.io/sentraacs/app`, `ghcr.io/sentraacs/genieacs`, `ghcr.io/sentraacs/freeradius`).

## Instalasi Cepat

Pastikan **Docker Engine** dan **Docker Compose v2** sudah terpasang pada host Linux (Ubuntu/Debian), lalu jalankan:

```bash
git clone https://github.com/sentraacs/deploy.git sentraacs
cd sentraacs
chmod +x install.sh
./install.sh
```

> **Kredensial Awal**: Username dan password Superadmin mengikuti `ADMIN_USERNAME` (default `admin`) dan `ADMIN_PASSWORD` (default `ChangeMe123!`) di `.env`. Segera ganti setelah login pertama kali.

## Profil Deployment

- `public-vps`: VPS publik dengan Caddy HTTPS otomatis (`APP_DOMAIN=domainanda.com`).
- `local-lan`: Server lokal LAN (`http://<IP-LAN>`).
- `local-cloudflare`: Server lokal di balik Cloudflare Tunnel (`CLOUDFLARE_TUNNEL_TOKEN`).
- `local-relay`: Server lokal dengan WireGuard Relay (`./relay/wg0.conf`).
- `vpn` (opsional): Menambahkan container **WireGuard (ROS7)** dan **OpenVPN (ROS6)** untuk tunnel MikroTik/NAS.

## Update Versi Terbaru

```bash
docker compose --env-file .env --profile public-vps --profile radius pull
docker compose --env-file .env --profile public-vps --profile radius up -d
```

## Lisensi

- SentraACS App & konfigurasi stack: Apache License 2.0 ([LICENSE](LICENSE))
- GenieACS (`1.2.16`): AGPL-3.0 (container terisolasi)
- FreeRADIUS (`3.2`): GPL-2.0 (container terisolasi)
