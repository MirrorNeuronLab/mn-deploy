# Hosted blueprint catalog

Production `install.sh` defaults to `--catalog github`, using
`MirrorNeuronLab/mn-blueprints` (the HTTPS equivalent of
`git@github.com:MirrorNeuronLab/mn-blueprints.git`). `install_dev.sh` defaults
to `--catalog local`, reading `MN_BLUEPRINT_LOCAL` or `$MN_HOME/blueprints`.
Development installers reject `host`.

The opt-in production `host` mode calls this separate HTTPS service. Its
`GET /v1/catalog` exposes the SDK's catalog projection, release version and
bundle digests. It never supplies a GAR credential or a raw source role.
`GET /v1/releases/vX.Y.Z/bundles/BLUEPRINT_ID.zip` requires a bearer download
token. The service reads the configured immutable release from private GAR
using its Cloud Run service account. Clients verify each ZIP's pinned SHA-256,
size, archive paths and blueprint identity before caching it. A failed refresh
does not replace a previously verified cache. No GitHub source checkout is used.

The initial release inventory is `package-index/blueprints.json` and contains
only `vc_assistant`. Add explicit inventory entries to publish more. Packages
include runtime Python payloads and resources; authorized download recipients
can inspect these files. This controls access to source distribution.

## Package a release

The publisher plans by default. It requires an existing **private generic** GAR
repository named `mirrorneuron-blueprints-private` by default, not the public
`mirrorneuron-binaries` repository. It never creates repositories or changes
GAR IAM. Package builds use the matching `mn-sdk` catalog reader and require
clean committed source checkouts when building directly for publication. ZIPs are reproducible; existing GAR bytes
must match on retry.

```sh
scripts/publish/publish-component.sh blueprints --version v5.1.1
MN_SDK_BIN=/path/to/mn-sdk scripts/publish/publish-component.sh blueprints \
  --version v5.1.1 --source-dir /Users/homer/Projects/otterdesk-blueprints \
  --apply
```

Use `--output /tmp/blueprints-v5.1.1` to build without uploading. Add
`--working-tree` to freeze uncommitted sources for review; this flag cannot
directly publish from a changing worktree. After reviewing that exact candidate,
use `--artifacts /tmp/blueprints-v5.1.1 --apply` to publish its verified bytes.
The uploader verifies authenticated downloads of every published file. Bundle
and catalog versions are independent of the aggregate platform release.

## Deploy the service

Give the serving service account Artifact Registry Reader on the private
repository and Secret Manager Secret Accessor on its download-token secret.
Use a separate build service account with Storage Object Viewer on the source
bucket, Artifact Registry Writer on `cloud-run-source-deploy`, and Logs Writer
on the project. It does not need blueprint repository or secret access.
Use a random secret of at least 32 characters, shared only with authorized
installations. Keep the GAR repository and its parent project free of public
read grants. Select a numeric Secret Manager version so rollouts are pinned.

```sh
scripts/dev/deploy-blueprint-catalog.sh --version v5.1.1 \
  --service-account CATALOG_ACCOUNT@PROJECT.iam.gserviceaccount.com \
  --build-service-account BUILD_ACCOUNT@PROJECT.iam.gserviceaccount.com \
  --download-secret mn-blueprint-download-token:1
# Add --apply after checking the plan.
```

The Cloud Run entry is public so metadata can be browsed; the application
authenticates every bundle download. It does not redirect clients to GAR.
Only `app.py` and its Dockerfile are sent in the service build context.
Deployment needs a published blueprint release and the matching SDK/client
release. This command does not publish other platform components or install
anything locally.

## Select the catalog

Save the download token in a private file (`chmod 600`), then use:

```sh
MN_BLUEPRINT_HOST_TOKEN_FILE=/absolute/path/catalog-download.token \
  ./install.sh --catalog host
```

The installer persists the URL and token **file path**, never the token itself.
The default service is `https://mn-blueprint-catalog-405629702817.us-central1.run.app`.
Set `MN_BLUEPRINT_HOST_URL` to use another deployment.
Catalog browsing does not need the download token; add/show/validate/run need
it when materializing a new release. No Google credentials are installed.
Use `mn blueprint update` to discover the service's new release. Hosted mode
does not accept Git revision overrides or `--offline`.
Use `MN_BLUEPRINT_LOCAL=/path/to/catalog ./install.sh --catalog local` for
a local production catalog, or `./install_dev.sh --catalog github` for a
GitHub development catalog. An explicit `--blueprint-repo` remains an override.
