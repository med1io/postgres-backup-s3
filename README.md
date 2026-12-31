# Introduction
This project provides Docker images to periodically back up a PostgreSQL database to AWS S3, and to restore from the backup as needed.

# Usage
## Backup
```yaml
services:
  postgres:
    image: postgres:18
    environment:
      POSTGRES_USER: user
      POSTGRES_PASSWORD: password

  backup:
    image: ghcr.io/med1io/postgres-backup-s3:18
    environment:
      SCHEDULE: '@weekly'     # optional
      BACKUP_KEEP_DAYS: 7     # optional
      PASSPHRASE: passphrase  # optional
      S3_REGION: region
      S3_ACCESS_KEY_ID: key
      S3_SECRET_ACCESS_KEY: secret
      S3_BUCKET: my-bucket
      S3_PREFIX: backup
      POSTGRES_HOST: postgres
      POSTGRES_DATABASE: dbname
      POSTGRES_USER: user
      POSTGRES_PASSWORD: password
```

- Images are tagged by the major PostgreSQL version supported: `15`, `16`, `17` or `18`.
- The `SCHEDULE` variable determines backup frequency. See go-cron schedules documentation [here](http://godoc.org/github.com/robfig/cron#hdr-Predefined_schedules). Omit to run the backup immediately and then exit.
- If `PASSPHRASE` is provided, the backup will be encrypted using GPG.
- Run `docker exec <container name> sh backup.sh` to trigger a backup ad-hoc.
- If `BACKUP_KEEP_DAYS` is set, backups older than this many days will be deleted from S3.
- Set `S3_ENDPOINT` if you're using a non-AWS S3-compatible storage provider.

## Restore
> [!CAUTION]
> DATA LOSS! All database objects will be dropped and re-created.

### ... from latest backup
```sh
docker exec <container name> sh restore.sh
```

### ... from specific backup
```sh
docker exec <container name> sh restore.sh <timestamp>
```

### ... into another database
Set `RESTORE_DATABASE` to restore into a database other than the one that was backed up, for example to rehearse a restore. The database has to exist.
```sh
docker exec <container name> sh -c '. ./env.sh; createdb -h $POSTGRES_HOST -p $POSTGRES_PORT -U $POSTGRES_USER restore_probe'
docker exec -e RESTORE_DATABASE=restore_probe <container name> sh restore.sh
```

`restore.sh` exits with an error if there is no backup, if it cannot be decrypted, or if `pg_restore` reports a problem.

### `S3_BUCKET` is the bucket's name, `S3_ENDPOINT` the provider's host
For Scaleway that is `S3_ENDPOINT: https://s3.nl-ams.scw.cloud` and `S3_BUCKET: my-bucket`. With the bucket's own host name in both, uploads work but land under a folder named after the host, and listing the bucket fails -- so only a restore with a timestamp works, not one of the latest backup.

# Development
## Build the image locally
`PG_VERSION` selects the PostgreSQL major version, and `ALPINE_VERSION` must be an Alpine release that ships `postgresql${PG_VERSION}-client`. See [`build-and-push-images.yml`](.github/workflows/build-and-push-images.yml) for the supported mapping.
```sh
DOCKER_BUILDKIT=1 docker build --build-arg ALPINE_VERSION=3.23 --build-arg PG_VERSION=18 .
```
## Test an image
Backs up a real PostgreSQL server into a local S3 server with an Object Lock, restores the backup and compares the data. CI runs it for every version before anything is published, and rebuilds the images every week.
```sh
docker build --build-arg ALPINE_VERSION=3.23 --build-arg PG_VERSION=17 -t postgres-backup-s3:test .
test/backup-restore.sh postgres-backup-s3:test 17
```
## Run a simple test environment with Docker Compose
```sh
cp template.env .env
# fill out your secrets/params in .env
docker compose up -d
```

# Acknowledgements
This project is a fork and re-structuring of @schickling's [postgres-backup-s3](https://github.com/schickling/dockerfiles/tree/master/postgres-backup-s3) and [postgres-restore-s3](https://github.com/schickling/dockerfiles/tree/master/postgres-restore-s3).

## Fork goals
These changes would have been difficult or impossible merge into @schickling's repo or similarly-structured forks.
  - dedicated repository
  - automated builds
  - support multiple PostgreSQL versions
  - backup and restore with one image

## Other changes and features
  - some environment variables renamed or removed
  - uses `pg_dump`'s `custom` format (see [docs](https://www.postgresql.org/docs/10/app-pgdump.html))
  - drop and re-create all database objects on restore
  - backup blobs and all schemas by default
  - no Python 2 dependencies
  - filter backups on S3 by database name
  - support encrypted (password-protected) backups
  - support for restoring from a specific backup by timestamp
  - support for auto-removal of old backups
