# SentraACS Deployment & CLI (`sentraacs/deploy`)

Repositori publik ini berisi installer interaktif, panel kontrol CLI `sentra`, dan konfigurasi Docker Compose berbasis **pre-built image** (`ghcr.io/sentraacs/*`) tanpa source code aplikasi.

## 1. Instalasi Cepat (STB / Mini PC Lokal & VPS)

```bash
git clone https://github.com/sentraacs/deploy.git /opt/sentraacs
cd /opt/sentraacs
sudo bash install.sh
```

Installer interaktif akan otomatis:
1. **Mendeteksi Hardware (RAM, CPU, Disk, Port)**:
   - **RAM ≥ 2 GB**: Direkomendasikan **Versi Full** (`Billing + FreeRADIUS + TR-069 GenieACS + WAHA + VPN`).
   - **RAM < 2 GB (STB / Mini PC 1 GB)**: Direkomendasikan **Mode Ringan** (`Billing + Voucher Hotspot + FreeRADIUS Lokal`) dan menawarkan pembuatan **Swap 2 GB** otomatis.
2. **Mengonfigurasi `.env`** (secret acak, akun Superadmin, IP LAN / Domain, `RADIUS_BIND_IP=0.0.0.0`, serta Firewall UFW).
3. **Menarik pre-built image** (`docker compose pull`), menyalakan container, memasang perintah `sentra`, dan menampilkan perintah `/radius add` untuk MikroTik.

## 2. Panel Kontrol CLI (`sentra`)

Ketik `sentra` (atau `sudo sentra`) di terminal kapan saja untuk membuka menu interaktif ala `bt` aaPanel:
- `(1)–(4)`: Restart / Stop / Start / Update image terbaru
- `(5)–(7)`: Ganti password & username Superadmin, reset limit login
- `(8)–(13)`: Lihat log, ubah IP Lokal/Domain, ubah port Web, lihat/ganti RADIUS Secret, ganti mode deployment, aktif/matikan layanan (`tr069`, `waha`, `vpn`)
- `(14)–(16)`: Lihat info default & setting MikroTik, backup database, bersihkan cache Docker
- `(99) Uninstall SentraACS`: Hapus total (dilengkapi opsi backup terakhir & konfirmasi `HAPUS-SENTRAACS`)
