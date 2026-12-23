# Recovery Test

performed on 2026-12-23 on `uit-web-prod`:

## Testing files restore

1. Suspend file backups: In `bgo1-prod/RAIL/uit-web-prod.yaml` set `files_suspend_backup: "true"`
2. Remove a file: `k exec -it deploy/drupal -- rm web/sites/default/files/media-icons/generic/video.png` 
3. Verify that the file is gone: `k exec -it deploy/drupal -- ls -lh web/sites/default/files/media-icons/generic/`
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
6. Verify that the removed file is back: `k exec -it deploy/drupal -- ls -lh web/sites/default/files/media-icons/generic/`
