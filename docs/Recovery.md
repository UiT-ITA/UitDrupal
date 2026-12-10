# Data Recovery

In an emergency, follow these procedures to restore any lost data:

- [Database](#database)
  - [Recovery to Latest](#recovery-to-latest)
  - [Point-in-Time Recovery](#point-in-time-recovery)

- [Files](#files)
  - [First: stop the backup](#first-stop-the-backup)
  - [Recovering to the state in S3](#recovering-to-the-state-in-s3)

- [Background](#background)
  - [Database](#database-1)
  - [Filesystem](#filesystem)

## Database

> **On production, a database restore is for real disasters only**, never to undo a release. Production is a living
> database: editors work and users submit forms all the time. A restore brings back the whole database as it was at
> the restore point, and everything since then is lost; Drupal data cannot be restored partially. Decide deliberately
> what will be lost before restoring. To undo a release, roll forward instead (see the www.uit.no repository,
> `docs/deployment.md`, "Rolling back").

For the database first decide on the type of recovery:

* for recovering from a physical issue (e.g. you deleted the database by mistake or there was an error on the file server) choose [**Recovery to Latest**](#recovery-to-latest).
* for recovering from a data-only problem (e.g. you dropped a table by mistake, ran a botched DELETE, etc.) choose [**Point-in-Time Recovery**](#point-in-time-recovery).

### Recovery to Latest

Recovering to the latest state is similar to initializing from an existing database (see [Instance.md](Instance.md#initialize-an-instance-from-an-existing-database)).

> Increasing `db_generation` deletes the current database cluster (see [Instance.md](Instance.md#initialize-an-instance-from-an-existing-database) for why).
> Its backups stay in the bucket and are used as the source of the restore.

* In `{cluster_name}/RAIL/{instance}.yaml`:

1. Increase the value of `db_generation`
2. Make sure `db_source_bucket` points to the bucket the instance uses for backups (`s3-bucket-prod` for prod, `s3-bucket-test` for all others)
3. Make sure `db_source_instance` points to the previous database generation of your instance (e.g. `uit-web-playground-db4` if restoring playground)
4. Set `db_recovery_target` to an empty object (`'{}'`)

Example:

```yaml
db_generation: "5"
db_source_bucket: s3-bucket-test
db_source_instance: uit-web-playground-db4
db_recovery_target: '{}'
```

* Commit and push the changes

* Wait for the database to be re-created and restored up to the latest log entry

### Point-in-Time Recovery

First you need to determine the point in time you want to recover to. In theory you could look at the WAL, determine
the entry with the erroneous statement (e.g. `DROP TABLE`) and restore to the point immediately before that. How to do that
is beyond the scope of this document, though.

In practice you should be able to guess a good-enough timestamp. Just keep in mind that:

* The further apart the timestamp is from when the issue occurred, the more data will be lost
* If you choose a timestamp AFTER the issue, you'll have to repeat the restore
* The timestamp is interpreted in the timezone given at its end. Use UTC (`+00`) to avoid confusion with
  Norwegian local time (CET/CEST)

There are limits to how far back you can go:

* Recovery starts from a base backup of the source generation, so you can only recover to a point in time
  **after the first base backup** of that generation (taken right after it was created). To go back further, use an older generation
  (e.g. `uit-web-playground-db3`) as `db_source_instance`, if its backups still exist.
* Backups are kept for **30 days** (`retentionPolicy` in `base/uit-web/s3-bucket-*.yaml`). Older points in time
  cannot be recovered.

Then:

* In `{cluster_name}/RAIL/{instance}.yaml`:

1. Increase the value of `db_generation`
2. Make sure `db_source_bucket` points to the bucket the instance uses for backups (`s3-bucket-prod` for prod, `s3-bucket-test` for all others)
3. Make sure `db_source_instance` points to the previous database generation of your instance (e.g. `uit-web-playground-db4` if restoring playground)
4. Set `db_recovery_target` to a JSON object defining the timestamp (e.g. `'{"targetTime": "2026-11-30 16:20:00.000000+00"}'`)

Example:

```yaml
db_generation: "5"
db_source_bucket: s3-bucket-test
db_source_instance: uit-web-playground-db4
db_recovery_target: '{"targetTime": "2026-11-30 16:20:00.000000+00"}'
```

* Commit and push the changes

* Wait for the database to be re-created and restored up to the target time

> `db_recovery_target` is only used when a database is created. After the restore, it is good practice to set it back to
> `'{}'`, so the next generation increase does not accidentally restore to the same old point in time again.

## Files

Files recovery is easiest when restoring to the state of the latest backup.

To restore files or file states that were not in the latest backup you need to either

* copy these files manually to the volume, using `kubectl` or
* prepare a subfolder with the desired state in the bucket, optionally using bucket versioning to revert files to previous versions or restore accidentally deleted files

### First: stop the backup

The file backup is a mirror, not a history: every run syncs the volume to S3 **with `--delete`**. If files were
deleted or damaged on the volume, the next backup run copies this broken state over the only good copy in S3.
On `prod` this happens every 15 minutes.

So, **as soon as you notice the problem**, before anything else:

1. In `{cluster_name}/RAIL/{instance}.yaml` set `files_suspend_backup: "true"`
2. Commit and push the changes, and make sure Flux applies them right away (if you have access, trigger it with
   `flux reconcile kustomization uit-it-webadm-{app_name}-{app_env} --with-source` in the namespace the RAIL file is applied to)
3. Check that the CronJob is suspended: `kubectl -n {namespace} get cronjob {app_name}-sync-files-to-s3` should show `SUSPEND True`

If a backup run already copied the broken state to S3, the only way back is bucket versioning (see above).

After the restore is complete and the files are verified, set `files_suspend_backup` back to `"false"`.
Because `files_generation` was increased, backups go to a new folder and the restored source is left untouched.

### Recovering to the state in S3

* In `{cluster_name}/RAIL/{instance}.yaml`:

1. Increase the value of `files_generation`
2. Make sure `files_source_bucket` points to the bucket the instance uses for backups (`s3-bucket-prod` for prod, `s3-bucket-test` for all others)
3. Make sure `files_source_instance` points to the previous files generation of your instance (e.g. `uit-web-playground-files4` if restoring playground) or to a folder where you prepared the desired state.
4. Set `files_suspend_restore` to `'true'` to actually run the restore job

Example:
 
```yaml
files_generation: "5"
files_source_bucket: s3-bucket-test
files_source_instance: uit-web-playground-files4
files_suspend_restore: "true"
```

* Commit and push the changes

* Wait for the files to be synced from S3

* Set `files_suspend_backup` back to `"false"` (see [above](#first-stop-the-backup))

## Background

### Database

#### The Write Ahead Log

As part of its ACID (Atomicity, Consistency, Isolation, Durability) promise the database
writes each transaction to a log file, the Write Ahead Log (WAL) before applying it to
the actual data.

This makes it possible for the database to always recover in a consistent state (without
any partially applied transactions) even after a hard crash (e.g. pulling the plug on the
server).

Consistent recovery is possible because at the time of the crash each transaction will either
have been

1. applied completely and written to both the log file and data files, or
2. just have been written to the log file, but not to data, or
3. not even have been written to the log file (completely)

For the first case, everything is fine already. For the second case, where the transaction
has been written to the log only, the transaction can be applied to the data from the information
in the log (rolled forward).

Only in the third case the transaction will be lost.

By only reporting a successful commit after having completely written the transaction to the
WAL, the database ensures that all acknowledged transactions survive even a hard crash.

Non-acknowledged transactions need to be verified / re-tried by the application.

#### Base backup and WAL streaming

The above makes it possible to implement a backup system that makes it possible to restore
the database to any arbitrary point in time (PiT recovery):

By periodically copying the database to a safe location (Base Backup) we already make it
possible to restore to any point in time where a base backup was taken.

In addition, by constantly streaming anything written to the WAL to a safe location we make
it possible to:

- first we restore the latest base backup taken BEFORE the PiT
- then we apply all changes in the WAL up to the desired PiT

This is exactly the path taken by CloudNativePG and offered by RAIL
for their recovery solution.

### Filesystem

Unfortunately for the filesystem a WAL feasible for streaming does not exist (yet).

PiT recovery is thus not possible for the filesystem and we must revert to
periodic backups in case of files.

Usually filesystem changes are much less frequent than database changes, though.
So in practice restoring to the latest snapshot is usually sufficient.
