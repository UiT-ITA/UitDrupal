# Deployment with Flux

Everything in this repository is deployed by [Flux](https://fluxcd.io/flux/). Nobody applies manifests with
`kubectl apply`: a change is deployed by committing it to `master`.

The build side (how www.uit.no builds the images) is documented in the www.uit.no repository in
`docs/deployment.md`. This page describes the cluster side.

## Two levels of Flux

### 1. RAIL's Flux: this repository → instances

RAIL runs Flux for our team in the parent namespace `uit-it-webadm`. It watches this repository through the
GitRepository `uit-it-webadm` and applies everything in `{cluster_name}/RAIL/` (e.g. `bgo1-test/RAIL/`).

Each file there contains (see [Instance](Instance.md)):

* a `SubnamespaceAnchor`, which creates the instance namespace `uit-it-webadm-{app_name}-{app_env}`
* a Flux `Kustomization`, which builds `{cluster_name}/{app_name}-{app_env}/` (and through it `base/uit-web`),
  replaces the `${...}` variables with the values from `postBuild.substitute`, decrypts the secrets with the key in
  Secret `sops-gpg` (see [Secrets](Secrets.md)) and applies the result to the instance namespace

Settings of the Kustomization that matter in practice:

* `prune: true`: resources removed from git are deleted from the cluster. This includes the database cluster when
  `db_generation` changes (see [Instance](Instance.md#initialize-an-instance-from-an-existing-database)).
* `wait: true` and `timeout: 10m0s`: a deployment counts as successful only when all resources are ready,
  including the post-deploy Job. If something is not ready in 10 minutes, the Kustomization is marked as failed.
  Flux retries every 2 minutes (`retryInterval`).
* `interval: 30m0s`: Flux re-applies everything every 30 minutes, undoing manual changes made with `kubectl`.
  A new commit is applied as soon as Flux sees it, without waiting for the interval.

### 2. Image automation: new images → this repository

Each instance runs its own image automation in its namespace (defined in `base/uit-web`). It watches the container
registry and commits new image tags to this repository. RAIL's Flux then deploys that commit like any other.

```
 www.uit.no (GitHub Actions)
   │ push to a branch mapped in .github/deploy-targets.yml
   ▼
 Azure Container Registry: uit/www-uit-no:{app_name}-{app_env}-<timestamp>, uit/www-uit-no-nginx:...
   │ ImageRepository scans the registry (every minute)
   ▼
 ImagePolicy selects the newest matching tag
   │
   ▼
 ImageUpdateAutomation `uit-drupal-push` updates the tags in
 {cluster_name}/{app_name}-{app_env}/kustomization.yaml and pushes a commit to master
 ("chore: update image tags for ...", author fluxcdbot)
   │
   ▼
 RAIL's Flux sees the commit and applies the instance
   │
   ▼
 Pods are replaced with the new image, the post-deploy Job runs `drush deploy`
```

Usually a new build is live a few minutes after the GitHub Actions workflow has finished.

## Image automation resources

| Resource | Name | What it does |
|----------|------|--------------|
| `ImageRepository` + `ImagePolicy` | `drupal` | `uit/www-uit-no`: tags matching `^{app_name}-{app_env}-<timestamp>Z$`, newest timestamp wins |
| `ImageRepository` + `ImagePolicy` | `nginx` | `uit/www-uit-no-nginx`: same tag pattern as `drupal` |
| `ImageRepository` + `ImagePolicy` | `rsyslog` | `uit/rsyslog-drupal`: tags like `8.26-0004`, highest wins |
| `ImageRepository` + `ImagePolicy` | `www-uit-no-aws-cli` | `uit/www-uit-no-aws-cli`: tags like `2.42-0004`, highest wins |
| `GitRepository` | `uit-drupal-push` | This repository, `master`, with write access (Secret `uit-drupal-credentials`) |
| `ImageUpdateAutomation` | `uit-drupal-push` | Updates the tags in `${rail_cluster}/${app_name}-${app_env}/` and pushes to `master` |

Because the `drupal` and `nginx` policies include `{app_name}-{app_env}` in the tag pattern, each instance only
picks up images built for it. Which branch builds for which instance is set in www.uit.no in
`.github/deploy-targets.yml`.

The tags are found through markers in the instance's `kustomization.yaml`:

```yaml
images:
  - name: uitcontainerregistry.azurecr.io/uit/www-uit-no
    newTag: uit-web-dev-2026-12-01T13-40-01Z # {"$imagepolicy": "uit-it-webadm-uit-web-dev:drupal:tag"}
```

The marker has the format `{namespace}:{ImagePolicy name}:tag`. A line without a correct marker is never updated.

The storybook instances (`base/uit-storybook`) use the same mechanism with their own `uit-drupal-push` automation.

## Post-deploy Job

`drupal-post-deploy` runs `scripts/deploy/post-deploy.sh` from www.uit.no in the new image: it waits for the
database, then runs `drush deploy` (database updates, config import, cache rebuild, deploy hooks).

Jobs cannot be changed once created. The Job has the annotation `kustomize.toolkit.fluxcd.io/force: enabled`, so when
the image tag changes, Flux deletes and re-creates it, and it runs once per release.

* Log: `kubectl logs job/drupal-post-deploy`
* Run again with the same image: `kubectl delete job drupal-post-deploy`, then Flux re-creates it on the next
  reconcile (trigger one with `flux reconcile`, see below)
* If it fails, the Flux Kustomization is reported as not ready. The new pods are running anyway, so the site may run
  new code against a database that was not updated. Fix the cause and run the Job again.

## Common tasks

All commands are run on the RAIL login host (see [Access](Access.md)).

### Check the state

```bash
# Instance Kustomizations (in the parent namespace)
flux -n uit-it-webadm get kustomizations

# Image automation of one instance
flux -n uit-it-webadm-uit-web-dev get images all
```

### Deploy now instead of waiting

```bash
# Look for new images now
flux -n uit-it-webadm-uit-web-dev reconcile image repository drupal
flux -n uit-it-webadm-uit-web-dev reconcile image repository nginx

# Apply the latest commit of this repository now
flux -n uit-it-webadm reconcile kustomization uit-it-webadm-uit-web-dev --with-source
```

### Roll back to an earlier build, or pin a version

The image automation always moves to the newest tag. A tag set back by hand is overwritten again within a minute
unless the automation is suspended first:

1. Suspend the automation of the instance:
   `flux -n uit-it-webadm-uit-web-dev suspend image update uit-drupal-push`
2. Set the earlier tag for both `www-uit-no` and `www-uit-no-nginx` in the instance's `kustomization.yaml` and push.
   Keep the `$imagepolicy` markers.
3. When the problem is fixed, resume it:
   `flux -n uit-it-webadm-uit-web-dev resume image update uit-drupal-push`

> Suspending with `flux suspend` is a change in the cluster, not in git. Tell the team about it, so nobody wonders
> why new builds are not deployed.

A rollback only changes the code. It does not undo database updates or config imports made by `drush deploy`.

> **Do not restore the production database to undo a release.** Production is a living database (editor work, form
> submissions), and a restore loses everything since the restore point. Fix a broken release by rolling forward.
> The rules for developers are in the www.uit.no repository, `docs/deployment.md`, "Rolling back".

### Stop deploying an instance

`flux -n uit-it-webadm suspend kustomization uit-it-webadm-uit-web-dev` stops Flux from applying changes to the
instance. Resume with `flux ... resume kustomization ...`. Use this only for a short time, e.g. during manual work
on the instance.
