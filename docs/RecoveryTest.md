# Recovery Test

performed on 2026-12-23 on `uit-web-prod`:

## Testing files restore

1. Suspend file backups: In `bgo1-prod/RAIL/uit-web-prod.yaml` set `files_suspend_backup: "true"`
2. Remove a file: `kubectl exec -it deploy/drupal -- rm web/sites/default/files/media-icons/generic/video.png` 
3. Verify that the file is gone: `kubectl exec -it deploy/drupal -- ls -lh web/sites/default/files/media-icons/generic/`
4. Initiate a restore in `bgo1-prod/RAIL/uit-web-prod.yaml`:

```patch
       # define how files are initialized
-      files_generation: "1"                                 # increase whenever you want to re-initialize/restore the filies
-      files_source_bucket: s3-bucket-test                   # define where to look for the source
-      files_source_instance: uit-web-dev-files1             # define the name of the instance to use as source
-      files_suspend_restore: "true"
+      files_generation: "2"                                 # increase whenever you want to re-initialize/restore the filies
+      files_source_bucket: s3-bucket-prod                   # define where to look for the source
+      files_source_instance: uit-web-prod-files1             # define the name of the instance to use as source
+      files_suspend_restore: "false"
```

5. Wait for the `uit-web-restore-files-from-s3-2` job to finish
6. Verify that the removed file is back: `kubectl exec -it deploy/drupal -- ls -lh web/sites/default/files/media-icons/generic/`

## Testing database restore

1. Connect to database: `kubectl exec -it uit-web-prod-db1-1 -- psql drupal`
2. Create table as "marker": `create table zz_shouldnt_be(id int, value text, primary key(id));`
3. Verify the table is there: `\d`
4. Initiate database restore:

```patch
       db_suspend_backup: "false"

       # define how the database is initialized
-      db_generation: "1"                                    # increase whenever you want to re-initialize the database
-      # db_source_bucket: s3-bucket-test                    # define where to look for the source
-      # db_source_instance: uit-web-dev-db3                 # define the name of the instance to use as source
-      # db_recovery_target: '{}'                            # define empty target for "latest" or timestamp for point-in-time
+      db_generation: "2"                                    # increase whenever you want to re-initialize the database
+      db_source_bucket: s3-bucket-prod                      # define where to look for the source
+      db_source_instance: uit-web-prod-db1                  # define the name of the instance to use as source
+      db_recovery_target: '{}'                              # define empty target for "latest" or timestamp for point-in-time

       # define how files are backed up
       files_backup_bucket: s3-bucket-prod
```

5. Wait for the cluster to be recreated and become healthy: `k get cluster -w`
6. Connect to database: `kubectl exec -it uit-web-prod-db2-1 -- psql drupal`
7. Create table as "marker": `create table zz_shouldnt_be(id int, value text, primary key(id));`
8. Verify the existence of all tables including the "marker" table: `\d`
9. Drop the marker table: `drop table zz_shouldnt_be;`
