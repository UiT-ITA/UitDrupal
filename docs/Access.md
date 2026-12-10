# Access and day-to-day work

The RAIL clusters are not reachable directly. You log in to a login host per cluster with SSH and run `kubectl`,
`flux` and `k9s` there. The [RAIL documentation](https://rail.uib.no/docs/intro.html#get-started) is the reference;
this page is a summary for uit-web.

## Getting access

1. Ask the UiB RAIL platform team (through [UiBhjelp](https://hjelp.uib.no)) for access to the `uit-it-webadm`
   namespace, and send them your SSH public key.
2. You get a **RAIL user name**. It is not your UiT or UiB user name.
3. The Kubernetes API authenticates you with your UiB account in the browser (OIDC). For that, the login host needs
   an SSH port forward to your machine (see below).

## SSH setup

Each cluster has its own login host: `login-01.{cluster}.rail.uhdc.no`, with the dash in the cluster name replaced
by a dot:

| Cluster | Login host |
|---------|------------|
| `bgo1-test` | `login-01.bgo1.test.rail.uhdc.no` |
| `bgo1-prod` | `login-01.bgo1.prod.rail.uhdc.no` |

Log in once to each host, so RAIL sets up your home directory:

```bash
ssh login-01.bgo1.test.rail.uhdc.no -l <rail-user-name>
```

Then find the port the browser login uses. It is different for each user and cluster:

```bash
ssh login-01.bgo1.test.rail.uhdc.no -l <rail-user-name> grep -- --listen-address=127.0.0.1: .kube/config | cut -d: -f2
```

Add an entry for each cluster to `~/.ssh/config`, with `<rail-user-name>` and `<port>` replaced by your values.

> Use exactly these `Host` names (`rail-bgo1-test`, `rail-bgo1-prod`). All commands in this documentation and in
> the scripts in `tools/` use them, so they work the same for everyone. If you already have an entry under another
> name, add these names to its `Host` line (e.g. `Host rail-test rail-bgo1-test`).

```
Host rail-bgo1-test
    HostName login-01.bgo1.test.rail.uhdc.no
    User <rail-user-name>
    LocalForward <port> localhost:<port>

Host rail-bgo1-prod
    HostName login-01.bgo1.prod.rail.uhdc.no
    User <rail-user-name>
    LocalForward <port> localhost:<port>
```

Now `ssh rail-bgo1-test` logs you in. When `kubectl` asks you to log in, open the URL it shows in your local browser.

The port forward is only needed for that browser login. With a second SSH session open to the same host, SSH warns
`bind ... Address already in use`. The session still works; only the browser login has to happen in the first one.

## Namespaces

| Namespace | Contents |
|-----------|----------|
| `uit-it-webadm` | Parent namespace: RAIL's Flux, the instance Kustomizations and the `sops-gpg` key |
| `uit-it-webadm-{app_name}-{app_env}` | One per instance, e.g. `uit-it-webadm-uit-web-dev` |

The default namespace in your kubeconfig does not work. Either pass `-n` with every command (as below), or set a
default:

```bash
kubectl config set-context --current --namespace=uit-it-webadm-uit-web-dev
```

The examples below use the dev instance. Set `NS` once to use them for another instance:

```bash
NS=uit-it-webadm-uit-web-dev
```

## Day-to-day commands

### Overview

```bash
kubectl -n $NS get pods
kubectl -n $NS get cluster              # database (CloudNativePG)
k9s -n $NS                              # interactive, quit with :q
```

### Drush and a shell in Drupal

```bash
# Shell in the Drupal container
kubectl -n $NS exec -it deploy/drupal -c drupal -- bash

# Single drush command
kubectl -n $NS exec deploy/drupal -c drupal -- drush status
kubectl -n $NS exec deploy/drupal -c drupal -- drush cr

# One-time login link
kubectl -n $NS exec deploy/drupal -c drupal -- drush uli --uri=https://uit-web-dev.bgo1.test.rail.uib.no

# SQL shell (via Drupal's database connection)
kubectl -n $NS exec -it deploy/drupal -c drupal -- drush sql:cli
```

`-c drupal` selects the Drupal container; without it, `kubectl` may pick the `php-fpm-exporter` sidecar.

Changes made inside a container (other than in the database and the files directory) are lost when the pod restarts.

### Logs

```bash
kubectl -n $NS logs deploy/drupal -c drupal --tail=100 -f   # PHP-FPM
kubectl -n $NS logs deploy/nginx --tail=100 -f              # access log
kubectl -n $NS logs deploy/rsyslog --tail=100 -f            # Drupal log messages (watchdog)
kubectl -n $NS logs deploy/drupal-cron --tail=100           # cron
kubectl -n $NS logs job/drupal-post-deploy                  # last deployment
```

Logs are also collected in OpenSearch, e.g. https://opensearch.bgo1.test.rail.uhdc.no, and metrics are in Grafana,
e.g. https://grafana.bgo1.test.rail.uhdc.no. See the [RAIL documentation](https://rail.uib.no/docs/intro.html#get-started)
for all URLs and for monitoring of backups.

### Restart

```bash
kubectl -n $NS rollout restart deploy/drupal deploy/drupal-cron
```

Needed after a secret has changed (see [Secrets](Secrets.md)). Other changes are deployed through git.

### Copy files

```bash
# From the instance to the login host
kubectl -n $NS cp -c drupal $(kubectl -n $NS get pod -l app.kubernetes.io/name=drupal -o name | head -1 | cut -d/ -f2):/var/www/html/web/sites/default/files/example.pdf ./example.pdf
```

Use `scp` to move files between the login host and your machine.

### Database dump for developers

Developers have no access to the clusters. To give them a copy of an instance's database, use
[tools/db-dump.sh](../tools/db-dump.sh). Run it from the repository root on your own machine, with the SSH setup
from [above](#ssh-setup). It streams the dump through SSH, so nothing is stored on the login host:

```bash
ssh rail-bgo1-test 'bash -s -- uit-web-dev' < tools/db-dump.sh > uit-web-dev-$(date +%F).sql.gz
```

For prod, use `rail-bgo1-prod` and the prod instance name. The script finds the current database cluster and its
primary, runs `pg_dump` inside the database pod (so the version always matches the server) and writes plain SQL
without owner and privilege statements, gzipped. Developers import it with:

```bash
ddev import-db --file=uit-web-dev-YYYY-MM-DD.sql.gz
```

> A dump of the production database contains personal data (user accounts, form submissions). Share it only
> through a channel UiT has approved for that, and delete it when it is no longer needed.

### Deployment state

```bash
flux -n uit-it-webadm get kustomizations     # all instances
flux -n $NS get images all                   # image automation of one instance
```

More in [Deployment with Flux](Flux.md#common-tasks).

## Rules

* **Change things through git.** Flux undoes manual changes to resources it manages (at the latest after 30 minutes).
  `kubectl` is for looking, debugging and one-off commands such as drush.
* **Be careful on prod.** Check that `NS` and the login host are the right ones before running anything that
  changes data.
