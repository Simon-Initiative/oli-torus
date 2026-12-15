# Deploy Torus on Kubernetes or Control Plane

Use this runbook to deploy a Torus container release and apply its PostgreSQL migrations. For an existing database, run migrations as a separate release job before rolling out the web and worker containers. Use the maintenance procedure below when a migration requires all older application processes to stop or when a separate Control Plane job is unavailable.

## Prepare the release

1. Confirm the Kubernetes context and namespace or the Control Plane organization, GVC, and location. Record the currently deployed image digest, runtime configuration references, and a recoverable PostgreSQL backup.
2. Review the migrations between the running and target commits. If old replicas can keep running against the migrated schema, leave them up during the migration. Otherwise, schedule downtime and drain and stop every Torus process that uses the database before migrating.
3. Select the image for the intended commit and confirm that it supports the target architecture. Record the registry digest and use the same digest in the migration job and app rollout.

## Choose the release image

### Production images from GitHub Actions

The GitHub Actions [Package workflow](../../.github/workflows/package.yml) normally builds Torus images and publishes them to GitHub Container Registry (GHCR) at `ghcr.io/simon-initiative/oli-torus`. For production, deploy the CI-built image from GHCR using the same verified digest tested in QA. Confirm that the target workloads can pull the image.

### Local builds for development and QA

For development and QA, build from a clean checkout of the intended commit and push directly to the target Control Plane organization’s registry. Set `org` to the target organization and `platform` to the workload’s architecture.

```bash
org='REPLACE_WITH_ORG'
platform='linux/amd64'
cpln image docker-login --org "$org"
revision=$(git rev-parse HEAD)
app_version=$(awk -F '"' '/^[[:space:]]+version: "/ {print $2; exit}' mix.exs)
tag="${org}.registry.cpln.io/oli-torus:sha-${revision}"
docker buildx build --platform "$platform" \
  --build-arg "SHA=$revision" --build-arg "APP_VERSION=$app_version" \
  --tag "$tag" --push .
docker buildx imagetools inspect "$tag"
```

If the target pins a platform-specific manifest, use the digest the registry reports for that platform.

## Run migrations separately

Use `/app/bin/oli eval "Oli.Release.migrate"` for routine schema changes. Use `/app/bin/oli eval "Oli.Release.migrate_and_seed"` when the release explicitly calls for seed data in an existing database. These commands start a separate release process with the deployment's runtime configuration and exit when finished. Use the intended database's secret references and give the migration job a database role that can apply the schema changes. Run one migration job per database at a time and require a successful exit before rolling out Torus.

### Kubernetes Job

Run a [Kubernetes Job](https://kubernetes.io/docs/concepts/workloads/controllers/job/) in the app's namespace. The example uses the runtime references from the Torus GitOps base. Match the target's effective environment, including explicit overrides, service account, image pull access, and database network policy. Use labels that allow database access and keep the migration pod out of the app's Service.

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: oli-torus-migrate-example
spec:
  backoffLimit: 0
  template:
    metadata:
      labels:
        app.kubernetes.io/name: oli-torus
        app.kubernetes.io/component: migration
    spec:
      serviceAccountName: app
      restartPolicy: Never
      containers:
        - name: migrate
          image: registry.example/oli-torus@sha256:REPLACE_WITH_RELEASE_DIGEST
          command: ["/app/bin/oli", "eval", "Oli.Release.migrate"]
          envFrom:
            - configMapRef:
                name: oli-torus-runtime-config
            - configMapRef:
                name: app-env
            - secretRef:
                name: app-secrets
```

Give the Job a unique release-specific name and save the configured manifest as `migration-job.yaml`. Set `context` and `namespace` to the approved target and `job_name` to the manifest's `metadata.name`.

```bash
kubectl --context "$context" -n "$namespace" create -f migration-job.yaml
kubectl --context "$context" -n "$namespace" wait --for=condition=complete \
  "job/$job_name" --timeout=15m
kubectl --context "$context" -n "$namespace" logs "job/$job_name"
```

If the Job fails or the wait times out, inspect its status and logs before retrying. Once it succeeds, promote the image through GitOps or update the Deployment with your deployment tooling. Use `kubectl rollout status deployment/<name>` to check the web and any separate worker Deployments. When adopting this procedure, replace any per-pod migration or setup init container in the target overlay so scaling or restarting the app does not repeat the release task.

### Control Plane migration job

Run an on-demand migration using a dedicated [Control Plane cron workload](https://docs.controlplane.com/guides/cli/workload/cron-run) in the target GVC. Configure it with the pinned release image, migration command, workload identity, and runtime secret references. Confirm it can reach PostgreSQL. Trigger one execution and wait for a successful result before patching the app's image. A [temporary workload](https://docs.controlplane.com/guides/cli/workload/run) using `cpln workload run --clone` is an option for an occasional migration. Verify the clone has database access under its own workload name.

## Control Plane maintenance procedure

The app is unavailable once the old replica stops and until the new release passes readiness. If the deployment has separate web and worker workloads, stop all older processes before running the migration. Coordinate manual changes with any controller that reconciles the workload.

1. Set the target workload, container, and image values. Save the original workload and prepare two patches. The first uses the new image, removes the original probes, and starts `sleep infinity`. The second uses the same image and restores the original container settings, including the default startup command and probes. Keep the snapshot private because it can contain runtime configuration.

   ```bash
   org='REPLACE_WITH_ORG'
   gvc='REPLACE_WITH_GVC'
   location='REPLACE_WITH_LOCATION'
   workload='REPLACE_WITH_WORKLOAD_NAME'
   container='REPLACE_WITH_CONTAINER_NAME'
   image='registry.example/oli-torus@sha256:REPLACE_WITH_RELEASE_DIGEST'

   umask 077
   workdir=$(mktemp -d)
   cpln workload get "$workload" --org "$org" --gvc "$gvc" -o json \
     > "$workdir/original.json"
   jq -e --arg name "$container" '
     select([.spec.containers[] | select(.name == $name)] | length == 1)
     | {spec: {containers: .spec.containers}}
   ' "$workdir/original.json" \
     > "$workdir/rollback.json"
   jq --arg name "$container" --arg image "$image" '
     .spec.containers |= map(if .name == $name then .image = $image else . end)
   ' "$workdir/rollback.json" > "$workdir/startup.json"
   jq --arg name "$container" '
     .spec.containers |= map(if .name == $name then
       del(.readinessProbe, .livenessProbe, .startupProbe)
       | .command = "/usr/bin/sleep" | .args = ["infinity"]
     else . end)
   ' "$workdir/startup.json" > "$workdir/maintenance.json"
   ```

2. Dry-run both patches with `cpln workload patch "$workload" --org "$org" --gvc "$gvc" --file <patch> --dry-run`. Confirm the target container and digest, the removed probes in the maintenance patch, and the original probes and startup settings in the startup patch. Recheck the live workload for changes since the snapshot before applying the maintenance patch.

   ```bash
   cpln workload patch "$workload" --org "$org" --gvc "$gvc" \
     --file "$workdir/maintenance.json"
   cpln workload get-deployments "$workload" --org "$org" --gvc "$gvc"
   cpln workload replica get "$workload" --org "$org" --gvc "$gvc" --location "$location"
   ```

3. Wait for the maintenance revision to be ready on the new digest and for the previous app container to terminate. Workload-level readiness alone can reflect an old replica during rollout. Set `replica` to the maintenance replica name. This command verifies the sleep process before running the migration and seed.

   ```bash
   cpln workload exec "$workload" --org "$org" --gvc "$gvc" \
     --location "$location" --replica "$replica" --container "$container" \
     -- /bin/sh -ec '
       test "$(cat /proc/1/comm)" = sleep
       cd /app
       ./bin/oli eval "Oli.Release.migrate_and_seed"
     '
   ```

4. After the release task exits successfully, restore the normal container configuration.

   ```bash
   cpln workload patch "$workload" --org "$org" --gvc "$gvc" \
     --file "$workdir/startup.json"
   ```

   Wait for the new application revision to become ready and the sleep replica to terminate. Read back the workload and confirm the image is the only lasting configuration change.

## Verify or recover

- Check the deployed digest and running commit. Confirm `/healthz` and `/readyz` both return HTTP 200 on the new release and that all packaged PostgreSQL migrations are up. `Ecto.Migrator.migrations/1` can inspect migration status from a release `eval` session using `Ecto.Migrator.with_repo/2`.
- If the migration or seed fails, pause the rollout and inspect the error and schema state. Some migrations can leave partial changes. Confirm what ran before retrying or restoring service on the prior image.
- If startup fails after migration, restore the previous image and original settings only after verifying that the old release works with the migrated schema. Use `rollback.json` for the Control Plane maintenance path, or revert the image in the Kubernetes deployment source. An image rollback leaves PostgreSQL as it is. An incompatible schema requires a separately reviewed database recovery procedure.
- Once the rollout or rollback is verified, remove the temporary configuration snapshots. Record the target, deployed digest, migration result, and health checks in the deployment record.
