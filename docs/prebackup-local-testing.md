# Local k8up PreBackupPod / S3 backup testing

This procedure tests the full backup and restore chain of the k8up `PreBackupPod`
(rclone `archive create` → restic S3 repo → folder restore → object copy back to S3)
without touching a real OpenWebUI deployment. All versions are known-good; adjust if
you use newer ones.

## 1. Prerequisites

- [minikube](https://minikube.sigs.k8s.io) with the `docker` driver
- [helm](https://helm.sh) v3
- [kubectl](https://kubernetes.io/docs/reference/kubectl/)
- [rclone](https://rclone.org) ≥ 1.76.1 locally
  (the pinned `backup.preBackup.image` is `rclone/rclone:1.76.1`, see known limitations)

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
    rpc_secret = "5dc014aa521b68c6f78cb2a2e4a2a0a4d1e0f7e0d0c9c2a4a1b0f0e4d1c2b3a5"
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

Create the three buckets and one key with read/write on all of them (same key is
reused for the restic repo and the file storage, keep it simple):

```bash
g() { kubectl -n garage exec deploy/garage -- /garage "$@"; }

g status   # copy the node ID (16 hex chars)
g layout assign -z dc1 -c 1G <NODE_ID>   # capacity must be at least 1024 bytes, e.g. 1G
g layout apply --version 1

g bucket create k8up-repo
g bucket create files
g bucket create restore
g key create laptop
g bucket allow k8up-repo --key laptop --read --write
g bucket allow files     --key laptop --read --write
g bucket allow restore   --key laptop --read --write
```

Note the key ID (`GK…`) and secret access key from `g key create laptop`. On the
laptop, expose the S3 API through a port-forward:

```bash
kubectl -n garage port-forward svc/garage 3900:3900 &
```

## 3. Install k8up

```bash
helm repo add k8up https://k8up-io.github.io/k8up
helm install k8up k8up/k8up --version 4.10.1 -n k8up-system --create-namespace
# chart 4.10.1 ships operator v2.16.1
```

## 4. Install chart backup resources without the app

The wrapper chart's own resources (Secret, Schedule, PreBackupPod) are enough — the
open-webui subchart stays out of the cluster. The `files` bucket below stands in for
the bucket the app writes its uploads to. Everything below runs in the test
namespace `k8up-test` (the operator in `k8up-system` watches all namespaces).

```bash
# in the chart repo root
helm dependency build
```

`local-test-values.yaml` (~20 lines). The `env: {}` line is required because of a
pre-existing chart bug outside this issue: `templates/redis.yaml` nil-pointers on
`.Values.env.REDIS_ENABLED` when `.Values.env` is unset, making the chart
unrenderable without `env` values (reproducible at base `ad1c572`; reported in the
PreBackupPod PR). No chart change here:

```yaml
env: {}
backup:
  enabled: true
  backend:
    existingSecret:
      name: backup-secrets
      repoPasswordKey: K8UP_REPO_PASSWORD
      s3AccessKey: K8UP_ACCESS_KEY
      s3SecretKey: K8UP_SECRET_KEY
    s3:
      endpoint: http://garage.garage.svc:3900
      bucket: k8up-repo
    promUrl: ""
  schedules:
    backup: "* * * * *"
openwebui:
  persistence:
    s3:
      endpointUrl: http://garage.garage.svc:3900
      bucket: files
      accessKeyExistingSecret: backup-secrets
      accessKeyExistingAccessKey: FILES_ACCESS_KEY
      secretKeyExistingSecret: backup-secrets
      secretKeyExistingSecretKey: FILES_SECRET_KEY
```

Create the referenced secret (5 keys; the garage key covers the restic repo and the
file bucket):

```bash
kubectl create namespace k8up-test
kubectl -n k8up-test create secret generic backup-secrets \
  --from-literal=K8UP_REPO_PASSWORD=test-repo \
  --from-literal=K8UP_ACCESS_KEY=<GK key ID> \
  --from-literal=K8UP_SECRET_KEY=<garage secret> \
  --from-literal=FILES_ACCESS_KEY=<GK key ID> \
  --from-literal=FILES_SECRET_KEY=<garage secret>
```

Render and apply only the k8up resources (`--show-only` skips the subchart
manifests):

```bash
helm template local . -f values.yaml -f local-test-values.yaml \
  --show-only templates/k8up-schedule.yaml \
  --show-only templates/prebackup-pod.yaml | kubectl apply -n k8up-test -f -

kubectl -n k8up-test get schedule,prebackuppod
```

## 5. Backup test

Write a few test files into the `files` bucket from the laptop (`:s3:` connection
string, provider `Other`, path-style):

```bash
mkdir -p test-data && echo hello > test-data/hello.txt
rclone copy test-data :s3:files/test-data \
  --s3-provider=Other --s3-endpoint=http://localhost:3900 \
  --s3-force-path-style=true \
  --s3-access-key-id=<GK key ID> --s3-secret-access-key=<garage secret>
```

The Schedule fires every minute and k8up creates the backup job:

```bash
kubectl -n k8up-test get jobs | grep backup
kubectl -n k8up-test logs job/<backup-job> | grep -iE "snapshot|prebackup"
```

k8up garbage-collects completed backup Jobs within ~1–2 minutes, so grab the job
logs promptly — or the pod logs right after completion. Also, k8up v2.16.1 with a
`* * * * *` schedule can log a cosmetic post-success ERROR
`cannot sync snapshots to the cluster ... already exists` — the job still
completes; ignore it.

Pass conditions:

- backup job reaches `Complete`
- log shows a restic `snapshot … saved` line whose stdin path ends in
  `.tar` (the rclone archive streamed through stdin)
- `kubectl -n k8up-test get prebackuppod` shows `local-prebackup`; while the job runs
  a pod named `local-prebackup` exists and is cleaned up afterwards
  (`kubectl -n k8up-test get pods`)

## 6. Restore test

K8up restores the latest snapshot into a folder on a PVC. Pre-create the claim and
the `Restore` resource:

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
      name: backup-secrets
      key: K8UP_REPO_PASSWORD
    s3:
      endpoint: http://garage.garage.svc:3900
      bucket: k8up-repo
      accessKeyIDSecretRef:
        name: backup-secrets
        key: K8UP_ACCESS_KEY
      secretAccessKeySecretRef:
        name: backup-secrets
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
the PreBackupPod, via `RCLONE_CONFIG_S3_*` env). Inside the pod use the named
`s3:` connection — an on-the-fly `:s3:` backend ignores the pod's
`RCLONE_CONFIG_S3_*` env and would connect anonymously, failing with 403 — the
laptop commands below keep `:s3:` because there the flags supply the config:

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
              name: backup-secrets
              key: FILES_ACCESS_KEY
        - name: RCLONE_CONFIG_S3_SECRET_ACCESS_KEY
          valueFrom:
            secretKeyRef:
              name: backup-secrets
              key: FILES_SECRET_KEY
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

Finally compare the source bucket with the restored bucket from the laptop:

```bash
rclone check :s3:files/ :s3:restore/ \
  --s3-provider=Other --s3-endpoint=http://localhost:3900 \
  --s3-force-path-style=true \
  --s3-access-key-id=<GK key ID> --s3-secret-access-key=<garage secret>
```

`0 differences found` = pass.

## 7. Known limitations

- **S3-export restore is broken with garage.** K8up ≤ 2.16.1 writes S3-export
  restores with AWS Signature V2, while garage only accepts V4
  (k8up-io/k8up#1284, fix merged but unreleased in 2.16.1). That is why this doc
  tests the folder-restore path and copies to S3 manually with rclone.
- **stdin snapshots are one blob.** restic sees a single `.tar` file per backup, so
  file-level deduplication is lost and every backup stores the whole file set again.
- **No k8up-managed restore-to-original-S3.** The original `files` bucket cannot be
  repopulated by k8up itself yet; the rclone copy step in section 6 stands in.
- **`rclone archive create` needs rclone ≥ 1.75.2** (older versions crash when
  writing to stdout), and 1.76.1 is pinned because archive `--stats` output was
  still being fixed.
