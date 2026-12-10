# Secrets

Secrets are stored in this repository, encrypted with [SOPS](https://github.com/getsops/sops) and PGP.
Flux decrypts them when it deploys (see [Deployment with Flux](Flux.md)).

> Never commit a secret unencrypted. Git keeps it in the history even after it is deleted, and the secret then
> has to be rotated.

## How it works

[.sops.yaml](../.sops.yaml) defines how files are encrypted:

| Files | What is encrypted |
|-------|-------------------|
| `*values.yaml` | the whole file |
| `*.yaml` | only `data` and `stringData` (so `kind`, `metadata` etc. stay readable) |
| `*.json` | only `auths`, `data` and `stringData` |

Each secret is encrypted for a list of PGP keys (recipients). Anyone holding the private key of one of them can
decrypt it. The recipients are:

| Fingerprint | Owner | Public key |
|-------------|-------|------------|
| `AFDB50935E640B5E952678DCBEE7F92A551628F5` | Flux in the `uit-it-webadm` namespace (`rail-uit-it-webadm`) | [sops-pgp-key.asc](../sops-pgp-key.asc) |
| `F03963B26E1D0D0307B5D54EF9CBD250501BDF40` | TODO | |
| `2D22B5B41611C07BDBEC03E75BDF4644E8CD8F78` | Robert Wunderer | [rwunderer-pgp-key.asc](../rwunderer-pgp-key.asc) |
| `DB0483A569C1A00F2EC8E02843CCBBFC81874413` | Stephan Zeidler | [szeidler-pgp-key.asc](../szeidler-pgp-key.asc) |

The private key of the Flux key is stored in the cluster as Secret `sops-gpg` in the namespace `uit-it-webadm`. Each
instance's Flux Kustomization refers to it (`spec.decryption`). Without the Flux key as a recipient, Flux cannot
deploy a secret.

## Setup

Install `sops` and `gpg`, then import the public keys of all recipients. SOPS needs all of them to encrypt:

```bash
gpg --import sops-pgp-key.asc rwunderer-pgp-key.asc szeidler-pgp-key.asc
```

To decrypt or edit secrets, you also need your own private key in your keyring, and your key must be a recipient
(see [Add a person](#add-a-person)).

## Working with secrets

Run all commands from the repository root, so SOPS finds `.sops.yaml`.

### Create a secret

1. Write the Secret as a normal manifest, using `stringData`:

   ```yaml
   apiVersion: v1
   kind: Secret
   metadata:
       name: drupal-example-apikey
   type: Opaque
   stringData:
       password: the-actual-key
   ```

2. Encrypt it in place **before** `git add`:

   ```bash
   sops encrypt -i base/uit-web/drupal-example-apikey.yaml
   ```

3. Add it to the `kustomization.yaml` of its directory, and reference it where it is needed
   (e.g. as `env` in `drupal-deployment.yaml`, `drupal-cron-deployment.yaml` and `post-deploy-job.yaml`).

### Read or change a secret

```bash
# Show decrypted
sops decrypt base/uit-web/openai-apikey.yaml

# Change: opens the decrypted file in $EDITOR and encrypts it again on save
sops edit base/uit-web/openai-apikey.yaml
```

After the change is deployed, restart the pods that use the secret. Kubernetes does not do this automatically:

```bash
kubectl rollout restart deploy/drupal deploy/drupal-cron
```

### Check that nothing is unencrypted

Every Secret file must contain a `sops:` block:

```bash
grep -rl "^kind: Secret" --include='*.yaml' base bgo1-* osl1-* | xargs grep -L "^sops:"
```

The command should print nothing.

### Add a person

Someone who can already decrypt has to do this:

1. Add the new person's public key to the repository as `{name}-pgp-key.asc` and import it
   (`gpg --import {name}-pgp-key.asc`).
2. Add the fingerprint to **all** `pgp:` lists in `.sops.yaml`.
3. Re-encrypt all existing secrets for the new list of recipients:

   ```bash
   grep -rl "^sops:" --include='*.yaml' --include='*.json' . | xargs -n1 sops updatekeys -y
   ```

4. Commit everything in one commit.

### Remove a person

Remove the fingerprint from `.sops.yaml` and run `sops updatekeys` as above. This only protects future changes: the
person can still decrypt every version in the git history. Rotate all secrets they had access to.

## Which secrets exist

The secrets in `base/uit-web` are **shared by all instances**, including prod:

| Secret | Used for |
|--------|----------|
| `db-drupal-user` | Database user and password. Only used when a database is created; changing it does not change the password of an existing database. |
| `feide-client-secret` | Feide (OpenID Connect) client ID and secret |
| `drupal-orgreg-apikey` | OrgReg API |
| `drupal-fs-utvekslingsavtaler-apikey` | FS API (exchange agreements) |
| `drupal-fs-graphql-emneoppbygging-apikey` | FS GraphQL API (course structure) |
| `drupal-iknowbase-graphql-studiekatalog-apikey` | iKnowBase GraphQL API (study catalogue) |
| `openai-apikey` | OpenAI API (Drupal AI) |
| `s3-bucket-test`, `s3-bucket-prod` | Access to the backup buckets (files `bucket-credentials-*.yaml`) |
| `uit-drupal-credentials` | Write access to this repository for the image automation (file `uit-drupal-push-secret.yaml`) |
| `uitcontainerregistry` | Pulling images from Azure Container Registry (`base/uitcontainerregistry-pull-secret`) |

Per instance, in `{cluster_name}/{app_name}-{app_env}/`:

| Secret | Used for |
|--------|----------|
| `drupal-hash-salt` | Drupal's `$settings['hash_salt']`. Must be different for each instance. |

If an instance needs a different value (e.g. prod using other API keys than the test instances), create the Secret
in the instance directory and remove it from `base/uit-web/kustomization.yaml` for all instances, or override it with a
Kustomize patch in the instance directory.
