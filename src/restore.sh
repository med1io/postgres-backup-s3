#! /bin/sh

set -eu
set -o pipefail

source ./env.sh

# The database to restore into. The backup is still looked up by
# POSTGRES_DATABASE, so a backup can be rehearsed into a scratch database.
target_database="${RESTORE_DATABASE:-$POSTGRES_DATABASE}"

s3_uri_base="s3://${S3_BUCKET}/${S3_PREFIX}"

if [ -z "$PASSPHRASE" ]; then
  file_type=".dump"
else
  file_type=".dump.gpg"
fi

# Never leave a decrypted dump behind, whatever goes wrong below.
trap 'rm -f db.dump db.dump.gpg' EXIT

if [ $# -eq 1 ]; then
  timestamp="$1"
  key_suffix="${POSTGRES_DATABASE}_${timestamp}${file_type}"
else
  echo "Finding latest backup..."
  # Match the timestamp too: "app" must not find a backup of "app_cache".
  timestamp_pattern="[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}"
  key_suffix=$(
    aws $aws_args s3 ls "${s3_uri_base}/${POSTGRES_DATABASE}_" \
      | awk '{ print $4 }' \
      | { grep -E "^${POSTGRES_DATABASE}_${timestamp_pattern}${file_type}\$" || true; } \
      | sort \
      | tail -n 1
  ) || {
    echo "Could not list the backups in ${s3_uri_base}/."
    exit 1
  }

  if [ -z "$key_suffix" ]; then
    echo "No ${file_type} backup of ${POSTGRES_DATABASE} found in ${s3_uri_base}/."
    exit 1
  fi
fi

echo "Fetching backup ${key_suffix} from S3..."
aws $aws_args s3 cp --no-progress "${s3_uri_base}/${key_suffix}" "db${file_type}"

if [ -n "$PASSPHRASE" ]; then
  echo "Decrypting backup..."
  gpg --decrypt --batch --passphrase "$PASSPHRASE" db.dump.gpg > db.dump
  rm db.dump.gpg
fi

conn_opts="-h $POSTGRES_HOST -p $POSTGRES_PORT -U $POSTGRES_USER -d $target_database"

echo "Restoring from backup into ${target_database}..."
if ! pg_restore $conn_opts --clean --if-exists db.dump; then
  echo "pg_restore reported errors, see above. The restore may be incomplete."
  exit 1
fi

echo "Restore complete."
