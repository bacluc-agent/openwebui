# Local k8up PreBackupPod / S3 backup testing

This procedure tests the full backup and restore chain of the k8up `PreBackupPod`
(rclone `archive create` → restic S3 repo → folder restore → object copy back to S3)
without touching a real OpenWebUI deployment. All versions are known-good; adjust if
you use newer ones.

The pod is gated on `.Values.backup.enabled` and wired to the same values the k8up
`Schedule` already uses: the endpoint and bucket come from
`backup.backend.s3.{endpoint,bucket}` and the credentials from
`backup.backend.existingSecret` (default keys `K8UP_ACCESS_KEY`/`K8UP_SECRET_KEY`;
`repoPasswordKey` is restic-only and unused by the pod).

**Shared-bucket semantic.** `backup.backend.s3.bucket` is the same bucket the
`Schedule` maps as the restic repository, so the prebackup pod tars the repo bucket
itself. Every snapshot therefore also contains restic repo-internal files, and the
repo grows self-referentially with every backup (see section 8). The bucket the
OpenWebUI app writes its uploads to (`openwebui.persistence.s3`) is explicitly out
of scope of this issue.

## 1. Prerequisites

- [minikube](https://minikube.sigs.k8s.io) with the `docker` driver
- [helm](https://helm.sh) v3 or v4 (multiple `--show-only` verified on v4.3.2)
- [kubectl](https://kubernetes.io/docs/reference/kubectl/)
- [docker](https://www.docker.com/) for the host-side rclone calls — they run the
  same image pinned in `templates/prebackup-pod.yaml` (`rclone/rclone:1.76.1`), so
  no local rclone binary is needed

```bash
minikube start --driver=docker
kubectl config current-context   # should be minikube
```

## 2. Local S3 with garage

Run a single-node [garage](https://garagehq.deuxfleurs.fr) S3 server (v2.6.0) in a
separate namespace as Deployment + PVC + Service. The exact `garage.toml` schema
changes between versions — consult the
[garage quick start](https://garagehq.deuxfleurs.fr/documentation/quick-start/) for
your version if any field is rejected.

```yaml
# garage.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: garage
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: garage-config
  namespace: garage
data:
  garage.toml: |
    metadata_dir = "/var/lib/garage/meta"
    data_dir = "/var/lib/garage/data"
    replication_factor = 1
    rpc_bind_addr = "[::]:3901"
    rpc_public_addr = "garage.garage.svc:3901"
    rpc_secret = "<generated rpc secret>"
    [s3_api]
    # rclone (and the chart's PreBackupPod env) default to SigV4 region
    # us-east-1, and garage validates the region, so it must match here
    s3_region = "us-east-1"
    api_bind_addr = "[::]:3900"
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: garage-data
  namespace: garage
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 5Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: garage
  namespace: garage
spec:
  replicas: 1
  selector:
    matchLabels:
      app: garage
  template:
    metadata:
      labels:
        app: garage
    spec:
      containers:
        - name: garage
          image: dxflrs/garage:v2.6.0
          # this image has no ENTRYPOINT — args alone would replace the (empty)
          # Cmd and crashloop, so the binary is invoked explicitly
          command: ["/garage"]
          args: ["server"]
          ports:
            - containerPort: 3900
            - containerPort: 3901
          volumeMounts:
            - name: config
              mountPath: /etc/garage.toml
              subPath: garage.toml
            - name: data
              mountPath: /var/lib/garage
      volumes:
        - name: config
          configMap:
            name: garage-config
        - name: data
          persistentVolumeClaim:
            claimName: garage-data
---
apiVersion: v1
kind: Service
metadata:
  name: garage
  namespace: garage
spec:
  selector:
    app: garage
  ports:
    - name: s3
      port: 3900
    - name: rpc
      port: 3901
```

```bash
kubectl apply -f garage.yaml
kubectl -n garage rollout status deploy/garage
```

`s3_region = "us-east-1"` is deliberate: rclone (and the chart's PreBackupPod env)
default to SigV4 region `us-east-1`, and garage validates the region, so local
garage must use `us-east-1` — or the PreBackupPod env would need a region
override, which is intentionally not added to keep behavior symmetric with the
restic repo side, which also uses the default region.

Create the two buckets and one key with read/write on both (the same key is reused
for the restic repo and the restore copy, keep it simple):

```bash
g() { kubectl -n garage exec deploy/garage -- /garage "$@"; }

# keep this exact ordering: buckets and keys can only be created after the
# layout is applied, else garage answers 500 "Layout not ready"
# on a fresh cluster the first `g status` can fail transiently with
# "unable to resolve rpc_public_addr … failed to lookup address information:
# Try again" — CoreDNS has not propagated yet, retry after a few seconds
g status   # copy the node ID (16 hex chars)
g layout assign -z dc1 -c 1G <NODE_ID>   # capacity must be at least 1024 bytes, e.g. 1G
g layout apply --version 1

g bucket create k8up-repo
g bucket create restore
g key create laptop
g bucket allow k8up-repo --key laptop --read --write
g bucket allow restore   --key laptop --read --write
```

Note the key ID (`GK…`) and secret access key from `g key create laptop`. On the
host, expose the S3 API through a port-forward (the docker commands in sections 5
and 6 reach it via `--network host`):

```bash
kubectl -n garage port-forward svc/garage 3900:3900 &
```

## 3. Install k8up

```bash
helm repo add k8up https://k8up-io.github.io/k8up
helm install k8up k8up/k8up --version 4.10.1 -n k8up-system --create-namespace
# chart 4.10.1 ships operator v2.16.1, including the PreBackupPod CRD
```

The chart's NOTES.txt prints the boilerplate "This Helm chart does not include
CRDs" — ignore it: chart 4.10.1 does install the 9 k8up CRDs, including
`prebackuppods.k8up.io`, so do not install CRDs manually.

## 4. Install chart backup resources without the app

The wrapper chart's own resources (Secret, Schedule, PreBackupPod) are enough — the
open-webui subchart stays out of the cluster. Everything below runs in the test
namespace `k8up-test` (the operator in `k8up-system` watches all namespaces).

The subchart tgz is needed for any render. `helm dependency build` is currently
broken because helm.openwebui.com serves an empty index, so fetch the upstream
release artifact instead. Its sha differs from the one in `Chart.lock` — upstream
artifact drift, harmless for template/apply; do not touch `Chart.lock`; `/charts`
is gitignored:

```bash
# in the chart repo root
gh release download open-webui-17.0.0 -R open-webui/helm-charts \
  -p 'open-webui-17.0.0.tgz' -D charts/
```

Create `local-test-values.yaml` — and later `backup-now.yaml`, `restore.yaml`
and `restore-copy.yaml` — outside the repo, e.g. in `/tmp`, so the repo stays
clean. The `env: {}` line is required because of a pre-existing
chart bug outside this issue: `templates/redis.yaml` nil-points on
`.Values.env.REDIS_ENABLED` when `.Values.env` is unset, making the chart
unrenderable without `env` values. No chart change here:

```yaml
env: {}
backup:
  enabled: true
  backend:
    s3:
      endpoint: "http://garage.garage.svc:3900"
      bucket: k8up-repo
    promUrl: ""
```

No `existingSecret` override — the chart defaults (`openwebui-pipeline-secrets`
with keys `K8UP_REPO_PASSWORD`/`K8UP_ACCESS_KEY`/`K8UP_SECRET_KEY`) are used
as-is. No `openwebui.persistence.s3` block — the app-files bucket stays out of
scope (see intro). The `backup.schedules` defaults are kept; the on-demand
`Backup` CR in section 5 makes the daily `0 1 * * *` cron irrelevant for the test —
applying the Schedule only proves the operator accepts it.

Create the referenced secret (3 keys; placeholders only — never commit real
credentials):

```bash
kubectl create namespace k8up-test
kubectl -n k8up-test create secret generic openwebui-pipeline-secrets \
  --from-literal=K8UP_REPO_PASSWORD=test-repo \
  --from-literal=K8UP_ACCESS_KEY=<GK key ID> \
  --from-literal=K8UP_SECRET_KEY=<garage secret>
```

Render and apply only the k8up resources (`--show-only` skips the subchart
manifests):

```bash
helm template local . -f values.yaml -f local-test-values.yaml \
  --show-only templates/k8up-schedule.yaml \
  --show-only templates/prebackup-pod.yaml | kubectl apply -n k8up-test -f -

kubectl -n k8up-test get schedule,prebackuppod
```

If your helm version rejects multiple `--show-only` flags in one call, render each
template separately and apply both:

```bash
helm template local . -f values.yaml -f local-test-values.yaml \
  --show-only templates/k8up-schedule.yaml | kubectl apply -n k8up-test -f -
helm template local . -f values.yaml -f local-test-values.yaml \
  --show-only templates/prebackup-pod.yaml | kubectl apply -n k8up-test -f -
```

## 5. Backup test

Seed a few sample files (one subdir included) into the SHARED repo bucket subtree
`k8up-repo/test-data/` from the host — the rclone call runs the pinned image via
docker, with `:s3:` flags supplying the config and `--network host` reaching the
port-forward:

```bash
mkdir -p test-data/sub
echo hello > test-data/hello.txt
echo world > test-data/sub/world.txt

docker run --rm --network host -v "$PWD:/data" --entrypoint rclone rclone/rclone:1.76.1 \
  copy /data/test-data :s3:k8up-repo/test-data/ \
  --s3-provider=Other --s3-endpoint=http://localhost:3900 \
  --s3-force-path-style=true \
  --s3-access-key-id=<GK key ID> --s3-secret-access-key=<garage secret>
```

Trigger the backup on demand with a `Backup` CR whose `spec.backend` mirrors the
rendered `Schedule` exactly — K8up's documented way to run a backup without waiting
for the cron; it gives a deterministic wait and avoids the cosmetic post-success
snapshot-sync ERROR the schedule path can log:

```yaml
# backup-now.yaml
apiVersion: k8up.io/v1
kind: Backup
metadata:
  name: backup-now
spec:
  backend:
    repoPasswordSecretRef:
      name: openwebui-pipeline-secrets
      key: K8UP_REPO_PASSWORD
    s3:
      endpoint: http://garage.garage.svc:3900
      bucket: k8up-repo
      accessKeyIDSecretRef:
        name: openwebui-pipeline-secrets
        key: K8UP_ACCESS_KEY
      secretAccessKeySecretRef:
        name: openwebui-pipeline-secrets
        key: K8UP_SECRET_KEY
```

```bash
kubectl apply -n k8up-test -f backup-now.yaml
kubectl -n k8up-test wait --for=condition=completed backup/backup-now --timeout=10m
```

The `Backup` CR sets no `promURL`, so the job logs a cosmetic
`prometheus send failed … connection refused` ERROR — k8up defaults the
pushgateway to 127.0.0.1 — ignore it, completion is unaffected. This is
distinct from the schedule-path snapshot-sync ERROR mentioned above.

k8up garbage-collects completed backup Jobs within ~1–2 minutes, so grab the job
logs promptly — or the pod logs right after completion:

```bash
kubectl -n k8up-test get jobs
kubectl -n k8up-test logs job/<backup-job> | grep -iE "snapshot|prebackup"
```

Pass conditions:

- the `Backup` CR reaches condition `completed`, the backup job reaches `Complete`
- the job log shows the prebackup command actually ran:
  `executing command {"command": "sh, -c, exec rclone archive create --format tar -q s3:$S3_BUCKET"}`
- restic archives the stdin stream with `--stdin-filename /k8up-test-prebackup.tar`
  (the rclone tar streamed through stdin) and finishes with
  `backup finished {"new files": 1, "errors": 0}`
- the k8up Snapshot CR records it:
  `kubectl -n k8up-test get snapshots.k8up.io` → PATHS `/k8up-test-prebackup.tar`
- `kubectl -n k8up-test get prebackuppod` shows `local-prebackup`; while the job
  runs a pod named `local-prebackup` exists and is cleaned up afterwards
  (`kubectl -n k8up-test get pods`)

There is no literal restic `snapshot … saved` line in operator v2.16.1 logs —
the `backup finished` line plus the Snapshot CR are the pass evidence.

The tar legitimately also contains restic repo files: the pod tars the very bucket
the restic repository lives in (shared-bucket semantic, see intro), so repo-internal
files appear next to `test-data/` in every snapshot.

## 6. Restore test

K8up restores the latest snapshot into a folder on a PVC. Pre-create the claim and
the `Restore` resource (backend same as the backup):

```yaml
# restore.yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: restore-pvc
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: k8up.io/v1
kind: Restore
metadata:
  name: restore-test
spec:
  backend:
    repoPasswordSecretRef:
      name: openwebui-pipeline-secrets
      key: K8UP_REPO_PASSWORD
    s3:
      endpoint: http://garage.garage.svc:3900
      bucket: k8up-repo
      accessKeyIDSecretRef:
        name: openwebui-pipeline-secrets
        key: K8UP_ACCESS_KEY
      secretAccessKeySecretRef:
        name: openwebui-pipeline-secrets
        key: K8UP_SECRET_KEY
  restoreMethod:
    folder:
      claimName: restore-pvc
```

```bash
kubectl apply -n k8up-test -f restore.yaml
kubectl -n k8up-test wait --for=condition=complete job -l k8up.io/type=restore --timeout=10m
```

The restore Job is created a few seconds after the Restore CR is applied — if the
wait errors with `no matching resources found`, retry ~10s later. The restore job
unpacks the restic snapshot into the claim. Copy the recovered
archive content back to the `restore` bucket with an rclone pod (same S3 config as
the PreBackupPod, via `RCLONE_CONFIG_S3_*` env; the secret keys are
`K8UP_ACCESS_KEY`/`K8UP_SECRET_KEY` — the test secret from section 4 simply has
no FILES_* keys, only the 3 K8UP_* keys; the chart still defines FILES_* keys
under `openwebui.persistence.s3`, which stays out of scope here).
Inside the pod use the named `s3:` connection — an on-the-fly `:s3:` backend
ignores the pod's `RCLONE_CONFIG_S3_*` env and would connect anonymously, failing
with 403 — the host commands below keep `:s3:` because there the flags supply the
config:

```yaml
# restore-copy.yaml
apiVersion: v1
kind: Pod
metadata:
  name: restore-copy
spec:
  containers:
    - name: rclone
      image: rclone/rclone:1.76.1
      command: ["sleep", "infinity"]
      env:
        - name: RCLONE_CONFIG_S3_TYPE
          value: s3
        - name: RCLONE_CONFIG_S3_PROVIDER
          value: Other
        - name: RCLONE_CONFIG_S3_ENDPOINT
          value: http://garage.garage.svc:3900
        - name: RCLONE_CONFIG_S3_FORCE_PATH_STYLE
          value: "true"
        - name: RCLONE_CONFIG_S3_ACCESS_KEY_ID
          valueFrom:
            secretKeyRef:
              name: openwebui-pipeline-secrets
              key: K8UP_ACCESS_KEY
        - name: RCLONE_CONFIG_S3_SECRET_ACCESS_KEY
          valueFrom:
            secretKeyRef:
              name: openwebui-pipeline-secrets
              key: K8UP_SECRET_KEY
      volumeMounts:
        - name: restore
          mountPath: /restore
  volumes:
    - name: restore
      persistentVolumeClaim:
        claimName: restore-pvc
```

```bash
kubectl apply -n k8up-test -f restore-copy.yaml
kubectl -n k8up-test wait --for=condition=ready pod/restore-copy
kubectl -n k8up-test exec restore-copy -- \
  sh -c 'mkdir -p /out && tar -xf /restore/*.tar -C /out && rclone copy /out s3:restore/'
```

Finally compare the seeded subtree of the source bucket with the restored bucket.
The check is scoped to `test-data/` on purpose — restic wrote its snapshot data
into `k8up-repo` after the tar was streamed, so a full-bucket check would compare
restic repo files that legitimately exist on one side only and is NOT expected to
pass:

```bash
docker run --rm --network host --entrypoint rclone rclone/rclone:1.76.1 \
  check :s3:k8up-repo/test-data/ :s3:restore/test-data/ \
  --s3-provider=Other --s3-endpoint=http://localhost:3900 \
  --s3-force-path-style=true \
  --s3-access-key-id=<GK key ID> --s3-secret-access-key=<garage secret>
```

`0 differences found` = pass.

## 7. Cleanup

```bash
kubectl delete namespace k8up-test garage k8up-system
kill %1   # the port-forward started in section 2
minikube delete
```

## 8. Known limitations

- **Shared-bucket semantic.** The pod tars the same bucket that hosts the restic
  repository, so every snapshot includes the repo contents and the repo grows
  self-referentially over repeated backups. The chart's existing retention
  (`keepLast: 7`, `keepDaily: 14`, weekly prune) mitigates the growth.
- **S3-export restore is broken with garage.** K8up ≤ 2.16.1 writes S3-export
  restores with AWS Signature V2, while garage only accepts V4
  (k8up-io/k8up#1284, fix merged but unreleased in 2.16.1). That is why this doc
  tests the folder-restore path and copies to S3 manually with rclone.
- **stdin snapshots are one blob.** restic sees a single `.tar` file per backup, so
  file-level deduplication is lost and every backup stores the whole file set
  again.
- **`rclone archive create` needs rclone ≥ 1.75.2** (older versions crash when
  writing to stdout), and 1.76.1 is pinned because archive `--stats` output was
  still being fixed.
- **Not verified locally:** real cloudscale S3 (TLS/SigV4 region nuances), real
  production secret contents, upstream CI deploy, long-term retention/prune
  behavior, and OpenWebUI app behavior (the open-webui subchart is render-only in
  this test).
