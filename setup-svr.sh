#!/bin/bash
# Setup server (SSH + Apache + PHP-FPM + MySQL/MariaDB) - Ubuntu & Debian
set -u

export DEBIAN_FRONTEND=noninteractive
# 'su' tanpa tanda '-' di Debian tidak memuat /usr/sbin ke PATH (sshd, a2enmod, adduser, dll ada di sana)
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
APT_OPTS=(-y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold")

# ------------------------------------------------------------
# Cek root & deteksi OS
# ------------------------------------------------------------
if [[ $EUID -ne 0 ]]; then
    echo "Script ini harus dijalankan sebagai root (sudo bash $0)."
    exit 1
fi

if [[ ! -r /etc/os-release ]]; then
    echo "Tidak bisa mendeteksi OS (/etc/os-release tidak ada)."
    exit 1
fi
. /etc/os-release
OS_ID="${ID:-unknown}"
CODENAME="${VERSION_CODENAME:-}"

case "$OS_ID" in
    ubuntu|debian) ;;
    *)
        echo "OS '$OS_ID' tidak didukung. Hanya Ubuntu dan Debian."
        exit 1
        ;;
esac

# ------------------------------------------------------------
# Fungsi: cek & perbaiki sources.list (khusus Debian)
# ------------------------------------------------------------
suite_ok() {
    # $1 = URL repo, $2 = suite. Cek format satu-baris (.list) dan deb822 (.sources)
    local url="$1" suite="$2" files
    files=$(ls /etc/apt/sources.list /etc/apt/sources.list.d/*.list 2>/dev/null)
    if [[ -n "$files" ]] && grep -hE "^\s*deb\s+.*${url}\s+${suite}\s+main contrib non-free non-free-firmware" $files >/dev/null 2>&1; then
        return 0
    fi
    files=$(ls /etc/apt/sources.list.d/*.sources 2>/dev/null)
    if [[ -n "$files" ]] && grep -hE "^Suites:.*\b${suite}\b" $files >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

fix_debian_sources() {
    echo "=== Mengecek APT sources untuk Debian ($CODENAME) ==="

    if [[ -z "$CODENAME" ]]; then
        echo "Codename Debian tidak terdeteksi, lewati pengecekan sources."
        return
    fi

    # Hapus baris repo cdrom
    if [[ -f /etc/apt/sources.list ]] && grep -qE '^\s*deb\s+cdrom:' /etc/apt/sources.list; then
        echo "Menghapus baris repo cdrom dari sources.list..."
        cp /etc/apt/sources.list "/etc/apt/sources.list.bak.$(date +%Y%m%d%H%M%S)"
        sed -i -E '/^\s*deb(-src)?\s+cdrom:/d' /etc/apt/sources.list
    fi

    local ok=1
    suite_ok "deb\.debian\.org/debian" "$CODENAME"                    || ok=0
    suite_ok "deb\.debian\.org/debian" "${CODENAME}-updates"          || ok=0
    suite_ok "security\.debian\.org/debian-security" "${CODENAME}-security" || ok=0

    if [[ $ok -eq 1 ]]; then
        echo "Sources sudah sesuai Debian $CODENAME, tidak diubah."
        return
    fi

    echo "Sources belum sesuai, menulis ulang /etc/apt/sources.list..."
    [[ -f /etc/apt/sources.list ]] && cp /etc/apt/sources.list "/etc/apt/sources.list.bak.$(date +%Y%m%d%H%M%S)"

    # Hindari duplikasi jika ada file deb822 bawaan installer
    if [[ -f /etc/apt/sources.list.d/debian.sources ]]; then
        mv /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list.d/debian.sources.bak
    fi

    cat > /etc/apt/sources.list <<EOF
deb https://deb.debian.org/debian ${CODENAME} main contrib non-free non-free-firmware
deb https://deb.debian.org/debian ${CODENAME}-updates main contrib non-free non-free-firmware
deb https://security.debian.org/debian-security ${CODENAME}-security main contrib non-free non-free-firmware
EOF
}

# ------------------------------------------------------------
# Input user
# ------------------------------------------------------------
echo "========================================"
echo "   SETUP SERVER - MODE INTERAKTIF"
echo "   OS terdeteksi: ${PRETTY_NAME:-$OS_ID}"
echo "========================================"

read -rp "Masukkan nama domain (misal: pkk.penajamkab.go.id): " DOMAIN
read -rp "Masukkan nama user Linux (misal: pkk): " USERNAME
read -rp "Masukkan port SSH baru (misal: 2110): " SSHPORT

# Validasi input
if [[ ! "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
    echo "Format domain tidak valid."; exit 1
fi
if [[ ! "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    echo "Nama user tidak valid (huruf kecil, angka, _ atau -)."; exit 1
fi
if [[ ! "$SSHPORT" =~ ^[0-9]+$ ]] || (( SSHPORT < 1024 || SSHPORT > 65535 )); then
    echo "Port SSH harus angka 1024-65535."; exit 1
fi

WEBROOT="/home/$USERNAME/public_html"

echo ""
echo "=== Ringkasan Input ==="
echo "OS           : ${PRETTY_NAME:-$OS_ID}"
echo "Domain       : $DOMAIN"
echo "User Linux   : $USERNAME"
echo "Web Root     : $WEBROOT"
echo "SSH Port     : $SSHPORT"
echo "========================================"
echo ""

read -rp "Lanjutkan proses instalasi? (y/n): " KONFIRMASI
if [[ "$KONFIRMASI" != "y" ]]; then
    echo "Dibatalkan."
    exit 1
fi

# ------------------------------------------------------------
# Sources (hanya Debian) & update sistem
# ------------------------------------------------------------
if [[ "$OS_ID" == "debian" ]]; then
    fix_debian_sources
fi

echo "=== Updating system ==="
apt-get update || { echo "apt update gagal, periksa sources/koneksi."; exit 1; }
apt-get upgrade "${APT_OPTS[@]}"

# ------------------------------------------------------------
# SSH
# ------------------------------------------------------------
echo "=== Installing SSH & setting port ==="
apt-get install "${APT_OPTS[@]}" openssh-server

cp /etc/ssh/sshd_config "/etc/ssh/sshd_config.bak.$(date +%Y%m%d%H%M%S)"

# Hapus semua baris Port lama (termasuk yang di-comment), taruh Port baru di baris paling atas
# (supaya tidak jatuh ke dalam blok "Match")
sed -i -E '/^\s*#?\s*Port\s+/d' /etc/ssh/sshd_config
sed -i "1i Port $SSHPORT" /etc/ssh/sshd_config

# Validasi konfigurasi sebelum restart
if ! command -v sshd >/dev/null 2>&1; then
    echo "Perintah sshd tidak ditemukan. Pastikan openssh-server terpasang dengan benar."
    exit 1
fi
if ! sshd -t; then
    echo "Konfigurasi SSH tidak valid, mengembalikan backup..."
    cp "$(ls -t /etc/ssh/sshd_config.bak.* | head -1)" /etc/ssh/sshd_config
    exit 1
fi

# Ubuntu 22.10+ memakai socket activation: port di sshd_config diabaikan jika ssh.socket aktif
if systemctl list-unit-files 2>/dev/null | grep -q '^ssh.socket'; then
    if systemctl is-enabled --quiet ssh.socket 2>/dev/null || systemctl is-active --quiet ssh.socket 2>/dev/null; then
        echo "ssh.socket terdeteksi, dinonaktifkan agar port baru dipakai."
        systemctl disable --now ssh.socket
    fi
fi
systemctl enable ssh
systemctl restart ssh

# Buka port di firewall jika UFW aktif
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    echo "UFW aktif, membuka port $SSHPORT/tcp, 80/tcp..."
    ufw allow "$SSHPORT"/tcp
    ufw allow 80/tcp
fi

# ------------------------------------------------------------
# User Linux
# ------------------------------------------------------------
echo "=== Creating Linux user (jika belum ada) ==="
if id "$USERNAME" &>/dev/null; then
    echo "User $USERNAME sudah ada."
else
    adduser --disabled-password --gecos "" "$USERNAME"
fi

read -rp "Set password untuk user $USERNAME sekarang? (y/n): " SETPASS
if [[ "$SETPASS" == "y" ]]; then
    passwd "$USERNAME"
else
    echo "Catatan: user tanpa password tidak bisa login SSH kecuali memakai SSH key."
fi

# ------------------------------------------------------------
# Apache
# ------------------------------------------------------------
echo "=== Installing Apache2 ==="
apt-get install "${APT_OPTS[@]}" apache2 wget
a2enmod rewrite proxy_fcgi setenvif

echo "=== Creating web directory ==="
mkdir -p "$WEBROOT"

echo "=== Downloading maintenance page ==="
wget -O "$WEBROOT/index.html" https://raw.githubusercontent.com/Zerstravorsch/bg_mt/refs/heads/main/index.html \
    || echo "Peringatan: gagal mengunduh halaman maintenance."

read -rp "Buat file info.php (phpinfo)? Hapus setelah dicek! (y/n): " MAKEINFO
if [[ "$MAKEINFO" == "y" ]]; then
    echo "<?php phpinfo();" > "$WEBROOT/info.php"
fi

# Owner & permission (home cukup bisa dilewati Apache; file web 644, folder 755)
chown -R "$USERNAME:$USERNAME" "/home/$USERNAME"
chmod 755 "/home/$USERNAME"
find "$WEBROOT" -type d -exec chmod 755 {} +
find "$WEBROOT" -type f -exec chmod 644 {} +

# ------------------------------------------------------------
# PHP-FPM (versi mengikuti repo OS: Ubuntu 24.04 = 8.3, Debian 13 = 8.4)
# ------------------------------------------------------------
echo "=== Installing PHP-FPM ==="
# Tidak memakai metapackage 'php' agar libapache2-mod-php tidak ikut terpasang
apt-get install "${APT_OPTS[@]}" php-fpm php-cli php-mysql php-xml php-mbstring php-curl php-zip php-gd

PHPVER=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
echo "Versi PHP terpasang: $PHPVER"

systemctl enable --now "php${PHPVER}-fpm"
a2enconf "php${PHPVER}-fpm"

# ------------------------------------------------------------
# VirtualHost
# ------------------------------------------------------------
echo "=== Creating Apache VirtualHost ==="
cat > "/etc/apache2/sites-available/$DOMAIN.conf" <<EOF
<VirtualHost *:80>
    ServerName $DOMAIN
    DocumentRoot $WEBROOT

    <Directory $WEBROOT>
        AllowOverride All
        Require all granted
    </Directory>

    <FilesMatch "\.php\$">
        SetHandler "proxy:unix:/run/php/php${PHPVER}-fpm.sock|fcgi://localhost/"
    </FilesMatch>

    ErrorLog \${APACHE_LOG_DIR}/$DOMAIN-error.log
    CustomLog \${APACHE_LOG_DIR}/$DOMAIN-access.log combined
</VirtualHost>
EOF

a2ensite "$DOMAIN.conf"
if apache2ctl configtest; then
    systemctl enable apache2
    systemctl reload apache2
else
    echo "Konfigurasi Apache bermasalah, periksa /etc/apache2/sites-available/$DOMAIN.conf"
fi

# ------------------------------------------------------------
# Database: MySQL di Ubuntu, MariaDB di Debian (Debian tidak punya mysql-server)
# ------------------------------------------------------------
if [[ "$OS_ID" == "debian" ]]; then
    echo "=== Installing MariaDB Server (pengganti MySQL di Debian) ==="
    apt-get install "${APT_OPTS[@]}" mariadb-server
    DBSERVICE="mariadb"
else
    echo "=== Installing MySQL Server ==="
    apt-get install "${APT_OPTS[@]}" mysql-server
    DBSERVICE="mysql"
fi
systemctl enable --now "$DBSERVICE"

# ------------------------------------------------------------
# Selesai
# ------------------------------------------------------------
echo "========================================"
echo "         INSTALASI SELESAI"
echo "========================================"
echo "OS           : ${PRETTY_NAME:-$OS_ID}"
echo "Domain       : http://$DOMAIN"
echo "Web Root     : $WEBROOT"
echo "PHP          : $PHPVER (FPM)"
echo "Database     : $DBSERVICE"
echo "SSH Port     : $SSHPORT"
echo "========================================"
echo ""
echo "PENTING: jangan tutup sesi SSH ini dulu. Tes login di terminal lain:"
echo "ssh -p $SSHPORT $USERNAME@IP_SERVER"
echo ""
echo "Langkah lanjutan yang disarankan:"
echo " - Jalankan 'mysql_secure_installation' untuk mengamankan database"
echo " - Hapus $WEBROOT/info.php jika sudah selesai dicek"
echo " - Pasang HTTPS (certbot) setelah DNS domain mengarah ke server"
echo ""
