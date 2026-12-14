#!/usr/bin/env bash
# Deploy only the catalog gateway; blueprint sources remain in private GAR.
set -euo pipefail
deploy=$(cd "$(dirname "$0")/../.." && pwd)
project=${MN_GAR_PROJECT:-mirrorneuron-public-packages}
region=${MN_GAR_LOCATION:-us-central1}
repository=mirrorneuron-blueprints-private
service=mn-blueprint-catalog
version="" account="" builder="" secret=""
apply=false
usage() {
  echo "Usage: scripts/dev/deploy-blueprint-catalog.sh --version vX.Y.Z --service-account EMAIL --build-service-account EMAIL --download-secret SECRET:VERSION [--project P] [--region R] [--repository R] [--service NAME] [--apply]"
  echo "Plan by default. The service account must already have private GAR Reader and Secret Manager access."
}
while [ "$#" -gt 0 ]; do
  case "$1" in
  --version | --service-account | --build-service-account | --download-secret | --project | --region | --repository | --service)
    [ "$#" -ge 2 ] && [ -n "$2" ] || {
      usage >&2
      exit 2
    }
    case "$1" in
    --version) version=$2 ;;
    --service-account) account=$2 ;;
    --build-service-account) builder=$2 ;;
    --download-secret) secret=$2 ;;
    --project) project=$2 ;;
    --region) region=$2 ;;
    --repository) repository=$2 ;;
    --service) service=$2 ;;
    esac
    shift 2
    ;;
  --apply)
    apply=true
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 2
    ;;
  esac
done
[[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && -n "$account" && -n "$builder" && "$secret" =~ ^[A-Za-z0-9_-]+:[0-9]+$ ]] || {
  usage >&2
  exit 2
}
command=("${MN_GCLOUD_BIN:-gcloud}" run deploy "$service" --project "$project" --region "$region"
  --source "$deploy/services/blueprint-catalog" --service-account "$account"
  --build-service-account "projects/$project/serviceAccounts/$builder"
  --allow-unauthenticated --max-instances 3 --concurrency 8 --memory 2Gi --cpu 1
  --set-env-vars "MN_CATALOG_GAR_PROJECT=$project,MN_CATALOG_GAR_LOCATION=$region,MN_CATALOG_GAR_REPOSITORY=$repository,MN_CATALOG_RELEASE=$version"
  --set-secrets "MN_CATALOG_DOWNLOAD_TOKEN=$secret" --quiet)
if [ "$apply" = true ]; then
  "${command[@]}"
else
  printf 'Plan:'
  printf ' %q' "${command[@]}"
  printf '\n'
fi
