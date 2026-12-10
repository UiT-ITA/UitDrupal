#!/usr/bin/env bash
#
# Dump the Drupal database of a uit-web instance as gzipped SQL to stdout.
#
# Runs where kubectl has access to the cluster, i.e. on the RAIL login host.
# The easiest way is to stream it from your own machine through SSH, so the
# dump never lands on the login host:
#
#   ssh rail-bgo1-test 'bash -s -- uit-web-dev' < tools/db-dump.sh > uit-web-dev-$(date +%F).sql.gz
#
# The dump is plain SQL without owner and privilege statements, so it can be
# imported locally with:
#
#   ddev import-db --file=uit-web-dev-YYYY-MM-DD.sql.gz
#
# Arguments:
#   $1  Instance name as in this repository, e.g. uit-web-dev
#       (namespace uit-it-webadm-<instance>)
#
# A dump of a production instance contains personal data. Handle it accordingly.

set -euo pipefail

usage() {
  echo "Usage: $0 <instance>   e.g. $0 uit-web-dev > dump.sql.gz" >&2
  exit 1
}

INSTANCE="${1:-}"
[[ "$INSTANCE" =~ ^[a-z0-9-]+$ ]] || usage
NS="uit-it-webadm-${INSTANCE}"
DATABASE="drupal"

if [ -t 1 ]; then
  echo "Error: stdout is a terminal. Redirect the output to a file, e.g. > ${INSTANCE}.sql.gz" >&2
  exit 1
fi

# The database cluster of the instance. There is normally exactly one; while
# db_generation is being changed, there can briefly be two.
read -r -a CLUSTERS <<< "$(kubectl -n "$NS" get clusters.postgresql.cnpg.io -o jsonpath='{.items[*].metadata.name}')"
if [ "${#CLUSTERS[@]}" -ne 1 ]; then
  echo "Error: expected exactly one database cluster in ${NS}, found: ${CLUSTERS[*]:-none}" >&2
  exit 1
fi
CLUSTER="${CLUSTERS[0]}"

# Current primary instance of the cluster.
POD=$(kubectl -n "$NS" get pods -l "cnpg.io/cluster=${CLUSTER},cnpg.io/instanceRole=primary" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
if [ -z "$POD" ]; then
  # Label used by older CloudNativePG versions
  POD=$(kubectl -n "$NS" get pods -l "cnpg.io/cluster=${CLUSTER},role=primary" -o jsonpath='{.items[0].metadata.name}')
fi
if [ -z "$POD" ]; then
  echo "Error: no primary pod found for database cluster ${CLUSTER} in ${NS}" >&2
  exit 1
fi

echo "Dumping database '${DATABASE}' of ${CLUSTER} (pod ${POD}) in ${NS} ..." >&2

# pg_dump runs inside the database pod, so its version always matches the server.
kubectl -n "$NS" exec "$POD" -c postgres -- \
  pg_dump --dbname="$DATABASE" --format=plain --no-owner --no-privileges \
  | gzip

echo "Done." >&2
