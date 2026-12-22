# Immich for Fedora

Install [Immich](https://github.com/immich-app/immich) (currently v4) on Fedora 45 without Docker, as systemd services.

 * Everything lives in `/var/lib/immich`. To change it, replace the path in this README, `install.sh` and both `.service` files.
 * Immich listens on `127.0.0.1:2283` and its machine learning service on `127.0.0.1:3003`.
 * Machine learning runs on the CPU only.
 * The build needs a few GB of RAM and disk space.

## 1. Install dependencies

``` bash
sudo dnf install \
        nodejs26 nodejs26-bin nodejs26-npm nodejs26-npm-bin \
        python3.13 uv cargo binaryen git curl unzip \
        perl-IO-Compress perl-IO-Compress-Brotli perl-Digest-SHA perl-Time-Piece \
        postgresql-server postgresql-contrib pgvector valkey restic
```

### libvips

Immich needs libvips 8.19, which is newer than Fedora's. Install it from [Remi's repository](https://rpms.remirepo.net), limited to its libvips packages:

``` bash
sudo dnf install https://rpms.remirepo.net/fedora/remi-release-45.rpm
sudo dnf config-manager setopt remi.includepkgs='vips*'
sudo dnf install vips-devel vips-heif vips-jxl vips-magick-im7
```

libvips hands some formats to ImageMagick, where a crafted upload can [run code](https://github.com/immich-app/immich/security/advisories/GHSA-q89f-h332-8q2h). Block the unsafe ones, as Immich's Docker image does. This applies system-wide:

``` bash
sudo sed -i 's#</policymap>#  <policy domain="coder" rights="none" pattern="{MSL,MVG,URL,HTTP,HTTPS,FTP,FILE,EPHEMERAL,VIDEO,TEXT,LABEL}"/>\n  <policy domain="delegate" rights="none" pattern="*"/>\n</policymap>#' /etc/ImageMagick-7/policy.xml
```

### HEIF and FFmpeg

RPM Fusion's libheif plugin decodes Apple's HEIC photos. [Jellyfin's FFmpeg](https://github.com/btecu/jellyfin-ffmpeg-fedora) is the build Immich uses:

``` bash
sudo dnf install https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm
sudo dnf install libheif-freeworld \
        https://github.com/btecu/jellyfin-ffmpeg-fedora/releases/download/v8.1.3-2/jellyfin-ffmpeg-8.1.3-2.1.fc45.x86_64.rpm
```

### VectorChord

[VectorChord](https://docs.vectorchord.ai/vectorchord/getting-started/installation.html) has no Fedora package, so install the prebuilt one for PostgreSQL 18:

``` bash
VCHORD=1.1.1
curl -fLO https://github.com/tensorchord/VectorChord/releases/download/$VCHORD/postgresql-18-vchord_${VCHORD}_$(uname -m)-linux-gnu.zip
unzip postgresql-18-vchord_${VCHORD}_$(uname -m)-linux-gnu.zip -d vchord
sudo install -m 644 vchord/sharedir/extension/* /usr/share/pgsql/extension/
sudo install -m 755 vchord/pkglibdir/vchord.so /usr/lib64/pgsql/
```

## 2. Create the `immich` user

``` bash
sudo useradd --system --home-dir /var/lib/immich/home --no-create-home --shell /sbin/nologin immich
sudo install -d -o immich -g immich -m 700 /var/lib/immich
```

## 3. Set up PostgreSQL

Allow password logins, which Fedora's default `ident` authentication refuses, and preload VectorChord:

``` bash
sudo postgresql-setup --initdb
sudo sed -i -E 's#^(host\s+all\s+all\s+(127\.0\.0\.1/32|::1/128)\s+)ident$#\1scram-sha-256#' /var/lib/pgsql/data/pg_hba.conf
echo "shared_preload_libraries = 'vchord'" | sudo tee -a /var/lib/pgsql/data/postgresql.conf
sudo systemctl enable --now postgresql valkey
```

Create the database, with a strong random password:

``` bash
sudo -u postgres psql <<'EOF'
CREATE USER immich WITH PASSWORD '{SOME_RANDOM_PASSWORD}' SUPERUSER;
CREATE DATABASE immich OWNER immich;
\c immich
CREATE EXTENSION vchord CASCADE;
EOF
```

## 4. Install Immich

Clone this repository somewhere the `immich` user can read, such as `/tmp`. Copy [env](env) and set `DB_PASSWORD` to the password above:

``` bash
sudo install -m 600 -o immich -g immich env /var/lib/immich/env
sudoedit /var/lib/immich/env
```

Then build, install and start Immich:

``` bash
sudo ./install.sh
```

Immich is now at http://localhost:2283. To reach it from other machines, put it behind an [HTTPS reverse proxy](https://docs.immich.app/administration/reverse-proxy). On a network you trust, you can instead set `IMMICH_HOST=0.0.0.0` in `/var/lib/immich/env`, restart Immich and open the port:

``` bash
sudo firewall-cmd --permanent --add-port=2283/tcp
sudo firewall-cmd --reload
```

Logs are in the journal: `journalctl -u immich -u immich-machine-learning`. The database is backed up nightly to `backups` in the photo folder.

## Update

Pull this repository and run `sudo ./install.sh` again. Setting `REV` in the script to a newer Immich version may need other changes too.

## Uninstall

This deletes the database and the photos in `/var/lib/immich`:

``` bash
sudo systemctl disable --now immich immich-machine-learning
sudo rm -r /etc/systemd/system/immich*.service*
sudo systemctl daemon-reload
sudo rm -rf /var/lib/immich
sudo userdel immich
sudo -u postgres psql -c 'DROP DATABASE immich' -c 'DROP USER immich'
```
