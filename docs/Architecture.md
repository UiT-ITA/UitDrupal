# How uit-web runs on the cluster

This page describes what one `uit-web` instance consists of at runtime. All of it is defined in
[base/uit-web](../base/uit-web) and is the same for every instance; only the parameters in
`{cluster_name}/RAIL/{app_name}-{app_env}.yaml` and the files in `{cluster_name}/{app_name}-{app_env}/` differ
(see [Instance](Instance.md)).

How code gets from the www.uit.no repository into the cluster is described in [Deployment with Flux](Flux.md).

## Overview

```
                    Internet
                       │  https://{app_name}-{app_env}.{rail_region}.{rail_env}.rail.uib.no
                       ▼
          ┌──────────────────────────┐
          │ Ingress (RAIL nginx)     │  TLS certificate from cert-manager (HARICA)
          │ ${app_name}-nginx        │  optional IP allow list (ip_whitelist)
          └────────────┬─────────────┘
                       ▼ :8080
          ┌──────────────────────────┐            ┌───────────────────────┐
          │ nginx (Deployment)       │  serves    │ files volume          │
          │ image www-uit-no-nginx   │◄───────────┤ PVC {app_name}-files  │
          └────────────┬─────────────┘            │ cephfs, ReadWriteMany │
                       ▼ FastCGI :9000            └───────────┬───────────┘
          ┌──────────────────────────┐                        │
          │ drupal (Deployment)      │◄───────────────────────┤ mounted at
          │ php-fpm, image www-uit-no│                        │ web/sites/default/files
          │ + php-fpm-exporter :9253 │                        │
          └───┬───────────┬──────────┘                        │
              │           │ logs (Monolog → syslog :514)      │
              │           ▼                                   │
              │   ┌─────────────────┐                         │
              │   │ rsyslog         │                         │
              │   └─────────────────┘                         │
              ▼ :5432                                         │
   ┌──────────────────────────────────┐         ┌─────────────┴────────────┐
   │ PostgreSQL (CloudNativePG)       │         │ drupal-cron (supercronic)│
   │ {app_name}-{app_env}-db{gen}     │◄────────┤ drupal-post-deploy Job   │
   │ 2 instances: primary + replica   │         │ file sync/restore Jobs   │
   └───────────────┬──────────────────┘         └─────────────┬────────────┘
                   │ WAL + base backups                       │ file backups
                   ▼                                          ▼
          ┌─────────────────────────────────────────────────────────┐
          │ S3 (Backblaze B2): UiT-NREC-webportal-backup-{test,prod}-00 │
          └─────────────────────────────────────────────────────────┘
```

## Components

| Component | Kind | Image | Purpose |
|-----------|------|-------|---------|
| `nginx` | Deployment + Service (`:8080`) | `uit/www-uit-no-nginx` | Entry point. Serves static files (from the image) and uploaded files (from the files volume), passes PHP requests to `drupal` via FastCGI. |
| `drupal` | Deployment + Service (`:9000`, metrics `:9253`) | `uit/www-uit-no` | PHP-FPM running Drupal. The `php-fpm-exporter` sidecar exposes PHP-FPM metrics, scraped by the `drupal` ServiceMonitor. |
| `drupal-cron` | Deployment | `uit/www-uit-no` | Runs [supercronic](https://github.com/aptible/supercronic) with the crontab from ConfigMap `drupal-crontab`. For jobs running more often than hourly. See [Cronjobs](Cronjobs.md). |
| `drupal-cronjob-hourly` | CronJob | `uit/www-uit-no` | Kubernetes CronJob for less frequent jobs. See [Cronjobs](Cronjobs.md). |
| `drupal-post-deploy` | Job | `uit/www-uit-no` | Runs `scripts/deploy/post-deploy.sh` from www.uit.no (`drush deploy`) once per release. See [Deployment with Flux](Flux.md#post-deploy-job). |
| `rsyslog` | Deployment + Service (`:514` TCP/UDP) | `uit/rsyslog-drupal` | Receives Drupal's log messages. Drupal sends them via Monolog when the image ships `web/sites/default/monolog.rsyslog.services.yml` (see `settings.php`). |
| `{app_name}-{app_env}-db{db_generation}` | CloudNativePG `Cluster` + `ScheduledBackup` | (RAIL operator) | PostgreSQL database. Drupal connects to the `-rw` service, which always points to the current primary. |
| `{app_name}-files` | PersistentVolumeClaim (5Gi, `rook-cephfs`, RWX) | | Drupal's public files directory, shared by all pods that need it. |
| `{app_name}-sync-files-to-s3` | CronJob | `uit/www-uit-no-aws-cli` | File backups to S3. See [Instance](Instance.md#filesystem-backups). |
| `{app_name}-restore-files-from-s3-{files_generation}` | Job (suspended by default) | `uit/www-uit-no-aws-cli` | File restore from S3. See [Recovery](Recovery.md#files). |
| Image automation | `ImageRepository`, `ImagePolicy`, `ImageUpdateAutomation`, `GitRepository` | | Picks up new image tags and commits them to this repository. See [Deployment with Flux](Flux.md). |

All application containers run as non-root (`www-data`, uid 33, for Drupal; uid 82 for nginx), without privilege
escalation and with all capabilities dropped.

## Configuration of the Drupal containers

The `drupal`, `drupal-cron` and `drupal-post-deploy` containers all use the same image and get the same configuration:

* **`settings.php`**: from ConfigMap `settings-php`, generated from `settings.php` in the instance directory and
  mounted at `web/sites/default/settings.php`. It reads everything else from environment variables.
* **Hash salt**: from Secret `drupal-hash-salt` (per instance), mounted at `/var/local/salt.txt`.
* **Database**: `POSTGRES_HOST` is `{app_name}-{app_env}-db{db_generation}-rw`, so it follows `db_generation`
  automatically. Username and password come from Secret `db-drupal-user`.
* **API keys and Feide**: environment variables from Secrets in `base/uit-web` (see [Secrets](Secrets.md)).

> Kubernetes does not restart pods when a Secret used as environment variable or `subPath` mount changes.
> After changing a secret, restart the deployments:
> `kubectl rollout restart deploy/drupal deploy/drupal-cron` (see [Access](Access.md#day-to-day-commands)).
> Changing `settings.php` restarts them automatically: the ConfigMap generator gives the ConfigMap a new name
> (hash suffix) on every change, which changes the pod template.

## Hostname and access restrictions

The Ingress uses the hostname `{app_name}-{app_env}.{rail_region}.{rail_env}.rail.uib.no`, e.g.
`uit-web-dev.bgo1.test.rail.uib.no`. The TLS certificate is issued automatically by cert-manager (HARICA).

To restrict access to certain networks, set `ip_whitelist` in the instance's `postBuild.substitute` to a
comma-separated list of CIDRs. Without it, the instance is public.

## Database

The database is a [CloudNativePG](https://cloudnative-pg.io/) cluster run by the RAIL operator (see the
[RAIL database documentation](https://rail.uib.no/docs/database.html)). It has two instances; if the primary fails,
the replica is promoted and the `-rw` service follows automatically.

A new database is always created by restoring a backup of another database (`bootstrap.recovery`), never empty.
Backups, `db_generation` and recovery are described in [Instance](Instance.md#backups) and [Recovery](Recovery.md).

## Monitoring and logs

RAIL provides Grafana (metrics) and OpenSearch (logs) per cluster, e.g. https://grafana.bgo1.test.rail.uhdc.no and
https://opensearch.bgo1.test.rail.uhdc.no. See the [RAIL documentation](https://rail.uib.no/docs/intro.html#get-started)
for all URLs and for monitoring of backups.

Metrics collected from uit-web:

* PHP-FPM via the `drupal` ServiceMonitor
* PostgreSQL via the CloudNativePG PodMonitor (`monitoring.enablePodMonitor`)

Custom dashboards are in [docs/dashboards/grafana](dashboards/grafana). They are uploaded to Grafana manually.
