#!/bin/bash

set -xeuo pipefail

REV=v4.0.1

IMMICH_PATH=/var/lib/immich
APP=$IMMICH_PATH/app
BUILD=$IMMICH_PATH/build

# Immich's Rust module, built by .github/workflows/native-core.yml
NATIVE_CORE=https://github.com/btecu/immich-fedora/releases/download/native-core-$REV/native-core-$REV-fc$(rpm -E %fedora)-$(uname -m).tar.gz

cd "$(dirname "$(realpath "$0")")"

if [[ "$(id -un)" != immich ]]; then
  # Check before stopping Immich
  if [[ -z "$(dnf -q repoquery --installed --whatprovides 'vips >= 8.19')" ]]; then
    echo "Immich needs libvips 8.19 or later. See README."
    exit 1
  fi

  if ! curl -fsSL --head -o /dev/null $NATIVE_CORE; then
    echo "Can't find the native-core build for Immich $REV on this Fedora version. See README."
    exit 1
  fi

  systemctl disable --now immich.service immich-machine-learning.service || true

  sudo -u immich ./install.sh

  cp immich*.service /etc/systemd/system/
  systemctl daemon-reload
  systemctl enable --now immich.service immich-machine-learning.service
  exit 0
fi

umask 077
# Prevent Javascript OOM
export NODE_OPTIONS="--max-old-space-size=4096"
export PATH="$HOME/.local/bin:$PATH"

# Keep the upload and cache directories. The home directory only holds build caches.
rm -rf $APP $BUILD $IMMICH_PATH/home
mkdir -p $APP/machine-learning $APP/geodata $APP/plugins/immich-plugin-core $BUILD $HOME/.local/bin $IMMICH_PATH/upload $IMMICH_PATH/cache

git clone https://github.com/immich-app/immich $BUILD/immich --depth=1 -b $REV
cd $BUILD/immich

# Database backups expect Debian's path to pg_dump and psql. Stop if the fix no longer applies
BACKUP=server/src/services/database-backup.service.ts
sed -i 's@/usr/lib/postgresql/${databaseMajorVersion}/bin/@/usr/bin/@' $BACKUP
grep -qF '`/usr/bin/${bin}`' $BACKUP

# Tools at the versions Immich pins
npm install --global --prefix $HOME/.local "$(node -p 'require("./package.json").packageManager')"
EXTISM_JS="$(sed -n 's@^"github:extism/js-pdk" = "\(.*\)"@\1@p' mise.toml)"
curl -fsSL https://github.com/extism/js-pdk/releases/download/$EXTISM_JS/extism-js-$(uname -m)-linux-$EXTISM_JS.gz | \
  gunzip > $HOME/.local/bin/extism-js
chmod 700 $HOME/.local/bin/extism-js

curl -fsSL $NATIVE_CORE | tar -xz -C native/crates/native_core_node

# Server, web and core plugin
FILTERS=(--filter @immich/sdk --filter @immich/plugin-sdk --filter @immich/plugin-core --filter immich --filter immich-web)
pnpm "${FILTERS[@]}" install --frozen-lockfile
pnpm "${FILTERS[@]}" --workspace-concurrency=1 build
pnpm --filter immich --prod --no-optional deploy $BUILD/server

cp -a $BUILD/server/. LICENSE $APP/
cp -a web/build $APP/www
cp -a packages/plugin-core/dist packages/plugin-core/manifest.json $APP/plugins/immich-plugin-core/

# Machine learning, on Fedora's build of the Python version Immich pins.
# watchfiles only reloads development servers, and would need Rust to build
UV_PROJECT_ENVIRONMENT=$APP/machine-learning/venv uv sync \
  --directory machine-learning \
  --python /usr/bin/python$(cat machine-learning/.python-version) \
  --frozen \
  --extra cpu \
  --no-dev \
  --no-install-project \
  --no-install-package watchfiles
cp -a machine-learning/immich_ml $APP/machine-learning/

# GeoNames, for reverse geocoding
curl -fsSL --parallel --remote-name-all --output-dir $APP/geodata \
  https://download.geonames.org/export/dump/admin1CodesASCII.txt \
  https://download.geonames.org/export/dump/admin2Codes.txt \
  https://download.geonames.org/export/dump/countryInfo.txt \
  https://download.geonames.org/export/dump/cities500.zip \
  https://raw.githubusercontent.com/nvkelso/natural-earth-vector/v5.1.2/geojson/ne_10m_admin_0_countries.geojson
unzip -q $APP/geodata/cities500.zip -d $APP/geodata
rm $APP/geodata/cities500.zip
date --iso-8601=seconds | tr -d "\n" > $APP/geodata/geodata-date.txt

cd /
rm -rf $BUILD $IMMICH_PATH/home
mkdir $IMMICH_PATH/home
