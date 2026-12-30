#!/usr/bin/env bash
#
# Backs up a real PostgreSQL server with the given image, restores the backup
# and compares the data. The bucket has versioning and an Object Lock, like a
# production backup bucket.
#
#   test/backup-restore.sh <image> <postgres major>

set -euo pipefail

image="$1"
postgres="$2"

name="backup-restore-test-$$"
bucket="test-backup-01"
s3_image="versity/versitygw:v1.12.0"

cleanup() {
  docker rm -f "$name-db" "$name-s3" >/dev/null 2>&1 || true
  docker network rm "$name" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "FAILED: $1" >&2
  exit 1
}

# in_image [docker options] -- command...
in_image() {
  local options=()
  while [ "$1" != "--" ]; do options+=("$1"); shift; done
  shift
  docker run --rm --network "$name" \
    -e POSTGRES_HOST="$name-db" -e POSTGRES_DATABASE=app \
    -e POSTGRES_USER=user -e POSTGRES_PASSWORD=password \
    -e S3_ENDPOINT="http://$name-s3" -e S3_BUCKET="$bucket" \
    -e S3_PREFIX=backups -e S3_REGION=nl-ams \
    -e S3_ACCESS_KEY_ID=key -e S3_SECRET_ACCESS_KEY=secretsecret \
    -e PASSPHRASE=passphrase \
    ${options[@]+"${options[@]}"} "$image" "$@"
}

s3() {
  in_image -- sh -c '. ./env.sh; aws $aws_args "$@"' sh "$@"
}

sql() {
  docker exec "$name-db" psql -v ON_ERROR_STOP=1 -qAt -U user -d "$1" -c "$2"
}

fingerprint() {
  sql "$1" "SELECT count(*), md5(string_agg(id || body, ',' ORDER BY id)) FROM messages"
}

echo "== Start PostgreSQL $postgres and an S3 server"
docker network create "$name" >/dev/null
docker run -d --name "$name-db" --network "$name" \
  -e POSTGRES_USER=user -e POSTGRES_PASSWORD=password -e POSTGRES_DB=app \
  "postgres:$postgres" >/dev/null
docker run -d --name "$name-s3" --network "$name" --tmpfs /data --tmpfs /versions \
  -e ROOT_ACCESS_KEY=key -e ROOT_SECRET_KEY=secretsecret -e VGW_REGION=nl-ams \
  "$s3_image" --port :80 posix --versioning-dir /versions /data >/dev/null

# Over TCP: during initdb the server listens on its socket only.
for attempt in $(seq 60); do
  docker exec "$name-db" pg_isready -q -h 127.0.0.1 -U user -d app && break
  [ "$attempt" -lt 60 ] || fail "PostgreSQL did not start"
  sleep 1
done
for attempt in $(seq 30); do
  s3 s3api list-buckets >/dev/null 2>&1 && break
  [ "$attempt" -lt 30 ] || fail "the S3 server did not start"
  sleep 1
done

s3 s3api create-bucket --bucket "$bucket" --object-lock-enabled-for-bucket \
  --create-bucket-configuration LocationConstraint=nl-ams >/dev/null
s3 s3api put-object-lock-configuration --bucket "$bucket" --object-lock-configuration \
  '{"ObjectLockEnabled":"Enabled","Rule":{"DefaultRetention":{"Mode":"COMPLIANCE","Days":1}}}'

# Large enough for a multipart upload (over 8 MB), which takes another path
# through the S3 API than a small file.
sql app "CREATE TABLE messages (id bigserial PRIMARY KEY, body text NOT NULL)"
sql app "INSERT INTO messages (body) SELECT md5(n::text) || ' Grüße' FROM generate_series(1, 500000) n"
expected=$(fingerprint app)

echo "== A restore without any backup fails"
if in_image -- sh restore.sh; then fail "restore.sh succeeded without a backup"; fi

echo "== Back up"
in_image -- sh backup.sh
keys=$(s3 s3 ls "s3://$bucket/backups/" | awk '{ print $4 }')
[ "$(echo "$keys" | wc -l | tr -d ' ')" = 1 ] || fail "expected one backup, got: $keys"
[[ "$keys" =~ ^app_(.+)\.dump\.gpg$ ]] || fail "unexpected backup name: $keys"
timestamp="${BASH_REMATCH[1]}"

echo "== Restore into a scratch database, leaving the original alone"
sql app "UPDATE messages SET body = 'changed since the backup' WHERE id = 1"
changed=$(fingerprint app)
sql app "CREATE DATABASE scratch"
in_image -e RESTORE_DATABASE=scratch -- sh restore.sh
[ "$(fingerprint scratch)" = "$expected" ] || fail "the scratch database differs from the backup"
[ "$(fingerprint app)" = "$changed" ] || fail "the original database was touched"

echo "== Restore over the original, by timestamp"
in_image -- sh restore.sh "$timestamp"
[ "$(fingerprint app)" = "$expected" ] || fail "the restored database differs from the backup"

echo "== A wrong passphrase and an unknown timestamp fail"
if in_image -e PASSPHRASE=wrong -- sh restore.sh; then fail "restored with a wrong passphrase"; fi
if in_image -- sh restore.sh 2000-01-01T00:00:00; then fail "restored a backup that does not exist"; fi
[ "$(fingerprint app)" = "$expected" ] || fail "a failed restore changed the database"

echo "== The schedule runs a backup"
output=$(in_image -e SCHEDULE="@every 2s" -- timeout 10 sh run.sh 2>&1 || true)
[[ "$output" == *"Backup complete."* ]] || fail "no scheduled backup within 10 seconds: $output"

echo "PASSED: $image against PostgreSQL $postgres"
