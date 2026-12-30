#! /bin/sh

set -eux
set -o pipefail

apk update

# install pg_dump / pg_restore for the target PostgreSQL major version
apk add postgresql${PG_VERSION}-client

# install gpg
apk add gnupg

apk add aws-cli

# install go-cron, pinned by checksum
# (from go-cron_0.0.5_checksums.txt of the release; upstream is archived)
case "$TARGETARCH" in
  amd64) go_cron_sha256=564c8291ef18879b300614e179cca3116506191cbc6b8e50448d274b256f2e67 ;;
  arm64) go_cron_sha256=adc760e969584a391e3d3d93facbc5a198d76981226f2d8c3b3b0217ac9c57d7 ;;
  *) echo "Unsupported architecture: $TARGETARCH"; exit 1 ;;
esac
go_cron_archive="go-cron_0.0.5_linux_${TARGETARCH}.tar.gz"
apk add curl
curl -fsSL "https://github.com/ivoronin/go-cron/releases/download/v0.0.5/${go_cron_archive}" -O
echo "${go_cron_sha256}  ${go_cron_archive}" | sha256sum -c -
tar xvf "$go_cron_archive" go-cron
rm "$go_cron_archive"
mv go-cron /usr/local/bin/go-cron
chmod u+x /usr/local/bin/go-cron
apk del curl


# cleanup
rm -rf /var/cache/apk/*
