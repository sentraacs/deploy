# SentraACS Deployment & CLI (`sentraacs/deploy`)

Repositori publik ini berisi installer interaktif, panel kontrol CLI `sentra`, dan konfigurasi Docker Compose berbasis **pre-built image** (`ghcr.io/sentraacs/*`) tanpa source code aplikasi.

## 1. Pasang Cepat (1 Baris Perintah)

Cukup copy-paste perintah berikut di terminal Linux (Ubuntu, Debian, atau Linux Mint):

```bash
curl -fsSL https://raw.githubusercontent.com/sentraacs/deploy/main/install.sh | sudo bash
```

Installer interaktif akan otomatis:
1. **Mengunduh konfigurasi ke `/opt/sentraacs`** dan memandu Anda langkah demi langkah (`1/5` → `5/5`).
2. **Mendeteksi Hardware (RAM, CPU, Disk, Port)**:
   - **RAM ≥ 2 GB**: Direkomendasikan **Versi Full** (`Billing + FreeRADIUS + TR-069 GenieACS + WAHA + VPN`).
   - **RAM < 2 GB (STB / Mini PC 1 GB)**: Direkomendasikan **Mode Ringan** (`Billing + Voucher Hotspot + FreeRADIUS Lokal`) serta menawarkan **Swap 2 GB** otomatis.
3. **Memeriksa Dukungan Kernel VPN** (`WireGuard`, `OpenVPN`, `Accel-PPP SSTP/L2TP`) agar kompatibel di berbagai VPS/Mini PC.
4. **Memasang perintah `sentra`** dan menampilkan perintah copy-paste `/radius add` untuk MikroTik.

## 2. Panel Kontrol CLI (`sentra`)

Ketik `sentra` (atau `sudo sentra`) di terminal kapan saja untuk membuka menu interaktif ala `bt` aaPanel:
- `(1)–(4)`: Restart / Stop / Start / Update image terbaru
- `(5)–(7)`: Ganti password & username Superadmin, reset limit login
- `(8)–(13)`: Lihat log, ubah IP Lokal/Domain, ubah port Web, lihat/ganti RADIUS Secret, ganti mode deployment, aktif/matikan layanan (`tr069`, `waha`, `vpn-*`)
- `(14)–(16)`: Lihat info default & setting MikroTik, backup database, bersihkan cache Docker
- `(99) Uninstall SentraACS`: Hapus total (dilengkapi opsi backup terakhir & konfirmasi `HAPUS-SENTRAACS`)

## 3. Pilihan Profil Manual Docker Compose

Jalankan dari `/opt/sentraacs`:

- **STB / Mini PC Lokal LAN — Mode Ringan 1 GB (Hotspot + Billing + FreeRADIUS)**:
  ```bash
  docker compose --env-file .env --profile local-lan --profile radius up -d
  ```
- **VPS Produksi — Mode Full (Billing + FreeRADIUS + TR-069 + WAHA)**:
  ```bash
  docker compose --env-file .env --profile public-vps --profile radius --profile tr069 --profile waha up -d
  ```
- **Server Lokal Tanpa IP Public**: gunakan `--profile local-cloudflare` atau `--profile local-relay`.

## 4. Isolasi Port Keamanan
- Hanya port web (`80`/`443` via `caddy`, dapat diubah melalui `APP_HTTP_PORT`) yang melayani HTTP/HTTPS.
- Port `1812/1813` UDP (`freeradius`) dan `7547` (`genieacs-cwmp`) diatur via `RADIUS_BIND_IP` / `GENIEACS_CWMP_BIND_IP`.
- Port `5432` (PostgreSQL), `27017` (MongoDB), `7557` (GenieACS NBI), dan `8080` (`sentraacs-app`) **tidak diekspos ke host sama sekali**.
