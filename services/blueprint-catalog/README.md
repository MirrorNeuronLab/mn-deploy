# Hosted blueprint catalog

A small HTTPS service that lists blueprints publicly and serves their packages to clients
with a download token. The packages stay in a private Google Artifact Registry (GAR)
repository, and clients never receive Google credentials.

`install.sh` uses it only with `--catalog host`. The default catalog is the GitHub
repository `MirrorNeuronLab/mn-blueprints`, and development installs use local files.

## Use the hosted catalog

```sh
./install.sh --catalog host
```

Browsing needs no token. `add`, `show`, `validate` and `run` need one to download a new
release; the installer writes a shared temporary token to `$MN_HOME/blueprint-host.token`.
Run `mn blueprint update` to find a new release. Hosted mode accepts neither Git revisions
nor `--offline`.

| Variable                       | Effect                                |
| ------------------------------ | ------------------------------------- |
| `MN_BLUEPRINT_HOST_TOKEN_FILE` | Use your own token file               |
| `MN_BLUEPRINT_HOST_URL`        | Use another deployment of the service |

> [!NOTE]
> The temporary token ships with the installer. It is shared access, not per-user
> authorization, and everyone who downloads a package can read the code in it.

## Change what is published

Run these from the `mn-deploy` checkout. Edits go to a private staging folder,
`dist/host-blueprints`, and nothing is live until `publish --apply`.

```sh
./scripts/release/blueprints-host.sh list                                  # What is live now
./scripts/release/blueprints-host.sh add /absolute/path/to/my_blueprint    # Stage a snapshot
./scripts/release/blueprints-host.sh remove my_blueprint                   # Remove from the next release
./scripts/release/blueprints-host.sh list --staged                         # Review
./scripts/release/blueprints-host.sh publish --version v5.1.2              # Build only
./scripts/release/blueprints-host.sh publish --version v5.1.2 --apply      # Publish and activate
```

- `add` copies the folder at once. Use `--replace` to take a newer snapshot.
- Staging starts from the live release, so entries you did not touch stay published.
- If another administrator published in the meantime, your staging folder is refused.
  Start again with `--work-dir PATH`.
- Editing needs the matching `mn-sdk` binary (`--sdk-bin PATH` or `MN_SDK_BIN`).
  Publishing needs `gcloud` with GAR upload and Cloud Run update rights.
- Published versions are immutable and are kept.

### Publish from source

`publish-component.sh blueprints` builds the inventory in
[blueprints.json](../../package-index/blueprints.json) from committed source. It only plans
unless you add `--apply`:

```sh
MN_SDK_BIN=/path/to/mn-sdk scripts/publish/publish-component.sh blueprints \
  --version v5.1.1 --source-dir /path/to/otterdesk-blueprints
```

Use `--output DIR` to build without uploading, and `--working-tree` to include uncommitted
files for review. Publish exactly what you reviewed with `--artifacts DIR --apply`. The
private repository, `mirrorneuron-blueprints-private` by default, must already exist.

## Deploy the service

```sh
scripts/dev/deploy-blueprint-catalog.sh --version v5.1.1 \
  --service-account CATALOG_ACCOUNT@PROJECT.iam.gserviceaccount.com \
  --build-service-account BUILD_ACCOUNT@PROJECT.iam.gserviceaccount.com \
  --download-secret mn-blueprint-download-token:1
```

Check the plan, then add `--apply`. Publish the blueprint release first.

| Account | Needs                                                                                                          |
| ------- | -------------------------------------------------------------------------------------------------------------- |
| Service | Artifact Registry Reader on the private repository; Secret Manager Secret Accessor on the token secret         |
| Build   | Storage Object Viewer on the source bucket; Artifact Registry Writer on `cloud-run-source-deploy`; Logs Writer |

Use a random token of at least 32 characters and pin a numeric secret version. Keep the
GAR repository and its project free of public read access. To end shared temporary access,
set `MN_CATALOG_TEMP_DOWNLOAD_TOKEN=""` on the service.

## HTTP interface

| Request                                            | Access       | Returns                                      |
| -------------------------------------------------- | ------------ | -------------------------------------------- |
| `GET /v1/catalog`                                  | Public       | Catalog entries, release version and digests |
| `GET /v1/releases/vX.Y.Z/bundles/BLUEPRINT_ID.zip` | Bearer token | One verified package                         |

Clients check each package's SHA-256, size, paths and identity before they cache it. A
failed refresh keeps the last verified copy.
