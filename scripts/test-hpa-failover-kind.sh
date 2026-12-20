#!/usr/bin/env bash
# End-to-end verification of capability row 7.2 on kind:
# 1. Negative template guard checks for HPA and production HA constraints.
# 2. metrics-server (pinned + sha256 verified) + charts/workload-resilience install & helm test.
# 3. HPA scale-up drill under load (proves currentReplicas and readyReplicas scale 1 -> >=2).
# 4. Degrade-to-manual failover drill: kill backend dependency, assert readiness probe flips
#    to False, Service endpoints drain to 0, pod /readyz & /api/work return 503 degraded_to_manual
#    while /livez stays 200, Service traffic is refused cleanly, and recovery passes helm test.
set -euo pipefail
cd "$(dirname "$0")/.."

NS="${RESILIENCE_NAMESPACE:-foundation-resilience}"
NODE_IMAGE="docker.io/library/node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400"
METRICS_SERVER_URL="https://github.com/kubernetes-sigs/metrics-server/releases/download/metrics-server-helm-chart-3.14.0/metrics-server-3.14.0.tgz"
METRICS_SERVER_SHA256="c2ca1185c01e6e7f53dd1b7d131f0c9b3fa50e003ed068b784563a1b5a3422a1"

TMP="$(mktemp -d)"
PF_PID=""
cleanup() {
  if [ -n "$PF_PID" ]; then
    kill "$PF_PID" >/dev/null 2>&1 || true
  fi
  kubectl -n "$NS" delete pod loadgen svc-refusal-probe --ignore-not-found >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "==> Step 0: Negative template guard checks for charts/workload-resilience"
expect_fail() {
  local why="$1"; shift
  if helm template neg charts/workload-resilience "$@" >/dev/null 2>&1; then
    echo "FAIL guard: $why (rendered, should be refused)"
    exit 1
  fi
  echo "ok   guard: $why"
}
expect_fail "minReplicas > maxReplicas refused" \
  -f adapters/local/values.yaml -f charts/workload-resilience/values-local.yaml \
  --set autoscaling.minReplicas=5 --set autoscaling.maxReplicas=2
expect_fail "minReplicas = 0 refused" \
  -f adapters/local/values.yaml -f charts/workload-resilience/values-local.yaml \
  --set autoscaling.minReplicas=0
expect_fail "targetCPUUtilizationPercentage too low (5%) refused" \
  -f adapters/local/values.yaml -f charts/workload-resilience/values-local.yaml \
  --set autoscaling.targetCPUUtilizationPercentage=5
expect_fail "production with minReplicas=1 refused" \
  -f adapters/gke/values.yaml -f charts/workload-resilience/values-production.yaml \
  --set autoscaling.minReplicas=1
expect_fail "latest tag refused" \
  -f adapters/local/values.yaml -f charts/workload-resilience/values-local.yaml \
  --set image.tag=latest
expect_fail "unpinned digest refused" \
  -f adapters/local/values.yaml -f charts/workload-resilience/values-local.yaml \
  --set image.digest=

echo "==> Step 1: Install cloud-adapter and create restricted namespace $NS"
helm upgrade --install cloud-adapter charts/cloud-adapter -n kube-system -f adapters/local/values.yaml --wait >/dev/null
kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted --overwrite >/dev/null

echo "==> Step 2: Install pinned metrics-server (3.14.0, sha256 verified)"
curl -fsSLo "$TMP/metrics-server-3.14.0.tgz" "$METRICS_SERVER_URL"
echo "${METRICS_SERVER_SHA256}  ${TMP}/metrics-server-3.14.0.tgz" | sha256sum -c -
helm upgrade --install metrics-server "$TMP/metrics-server-3.14.0.tgz" \
  -n kube-system \
  --set "args[0]=--kubelet-insecure-tls" \
  --set "args[1]=--kubelet-preferred-address-types=InternalIP" \
  --set "args[2]=--metric-resolution=10s" \
  --wait --timeout 3m >/dev/null

for _ in $(seq 1 40); do
  if kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes >/dev/null
echo "ok   metrics-server API is serving node/pod metrics"

echo "==> Step 3: Install charts/workload-resilience and run baseline helm test"
helm upgrade --install workload-resilience charts/workload-resilience \
  -n "$NS" \
  -f adapters/local/values.yaml \
  -f charts/workload-resilience/values-local.yaml \
  --wait --timeout 5m
helm test workload-resilience -n "$NS" --logs --timeout 2m

initial_ready="$(kubectl -n "$NS" get deploy workload-resilience -o jsonpath='{.status.readyReplicas}')"
echo "ok   baseline readyReplicas=${initial_ready}"

echo "==> Step 4 (HPA drill): Generate CPU load and assert HPA scales workload-resilience to >= 2 replicas"
kubectl -n "$NS" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: loadgen
  labels:
    org.profile: foundation
    org.owner: platform-foundation
    org.repo: foundation-cluster
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    fsGroup: 1000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: loadgen
      image: ${NODE_IMAGE}
      imagePullPolicy: IfNotPresent
      command:
        - node
        - --input-type=module
        - -e
        - |
          const url = "http://workload-resilience:80/api/work?ms=300";
          const workers = Array.from({ length: 6 }, async () => {
            for (let i = 0; i < 600; i++) {
              try { await fetch(url); } catch {}
            }
          });
          await Promise.all(workers);
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      resources:
        requests:
          cpu: 20m
          memory: 32Mi
        limits:
          cpu: 100m
          memory: 96Mi
EOF

scaled=0
for i in $(seq 1 60); do
  desired="$(kubectl -n "$NS" get hpa workload-resilience -o jsonpath='{.status.desiredReplicas}' 2>/dev/null || echo 0)"
  ready="$(kubectl -n "$NS" get deploy workload-resilience -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0)"
  util="$(kubectl -n "$NS" get hpa workload-resilience -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}' 2>/dev/null || echo n/a)"
  if [ "${desired:-0}" -ge 2 ] && [ "${ready:-0}" -ge 2 ]; then
    echo "ok   HPA scaled up under load: desiredReplicas=${desired}, readyReplicas=${ready}, cpuUtil=${util}% (tick ${i})"
    scaled=1
    break
  fi
  sleep 3
done
kubectl -n "$NS" delete pod loadgen --ignore-not-found >/dev/null 2>&1 || true

if [ "$scaled" -ne 1 ]; then
  echo "FAIL: HPA did not scale workload-resilience to >= 2 ready replicas under load"
  kubectl -n "$NS" describe hpa workload-resilience || true
  kubectl -n "$NS" top pods || true
  exit 1
fi

echo "==> Step 5 (Degrade-to-manual failover drill): Kill backend dependency and assert probe flip + clean traffic refusal"
kubectl -n "$NS" scale deploy/workload-resilience-backend --replicas=0 >/dev/null
kubectl -n "$NS" wait --for=delete pod -l app.kubernetes.io/component=backend --timeout=60s >/dev/null 2>&1 || true

flipped=0
for _ in $(seq 1 30); do
  ready="$(kubectl -n "$NS" get deploy workload-resilience -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
  if [ -z "$ready" ] || [ "$ready" = "0" ]; then
    flipped=1
    break
  fi
  sleep 2
done
if [ "$flipped" -ne 1 ]; then
  echo "FAIL: readiness probe did not flip to 0 readyReplicas after killing backend (got readyReplicas=${ready})"
  kubectl -n "$NS" get pods -o wide
  exit 1
fi
echo "ok   readiness probe flipped: workload-resilience readyReplicas=0"

# Verify Service EndpointSlice has 0 ready endpoints.
ready_eps="$(kubectl -n "$NS" get endpoints workload-resilience -o jsonpath='{.subsets[0].addresses[*].ip}' 2>/dev/null || true)"
if [ -n "$ready_eps" ]; then
  echo "FAIL: Service workload-resilience still has ready endpoints after backend failure: $ready_eps"
  exit 1
fi
echo "ok   Service workload-resilience drained to 0 ready endpoints"

# Verify pod stays Running (liveness alive) and directly refuses traffic with 503 degraded_to_manual.
FRONT_POD="$(kubectl -n "$NS" get pods -l app.kubernetes.io/component=frontend -o jsonpath='{.items[0].metadata.name}')"
PHASE="$(kubectl -n "$NS" get pod "$FRONT_POD" -o jsonpath='{.status.phase}')"
test "$PHASE" = "Running" || { echo "FAIL: expected degraded pod to stay Running, got $PHASE"; exit 1; }

kubectl -n "$NS" port-forward "pod/${FRONT_POD}" 18088:8080 >/tmp/resilience-pf.log 2>&1 &
PF_PID=$!
for _ in $(seq 1 20); do
  if curl -sS http://127.0.0.1:18088/livez >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done

LIVE_CODE="$(curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:18088/livez)"
test "$LIVE_CODE" -eq 200 || { echo "FAIL: expected /livez 200 while degraded, got $LIVE_CODE"; exit 1; }

READY_CODE="$(curl -sS -o "$TMP/readyz.json" -w '%{http_code}' http://127.0.0.1:18088/readyz)"
test "$READY_CODE" -eq 503 || { echo "FAIL: expected /readyz 503 when backend is down, got $READY_CODE"; cat "$TMP/readyz.json"; exit 1; }
grep -q '"mode":"manual"' "$TMP/readyz.json" || { echo "FAIL: expected mode=manual in /readyz"; cat "$TMP/readyz.json"; exit 1; }

WORK_CODE="$(curl -sS -o "$TMP/work.json" -w '%{http_code}' http://127.0.0.1:18088/api/work)"
test "$WORK_CODE" -eq 503 || { echo "FAIL: expected /api/work 503 when backend is down, got $WORK_CODE"; cat "$TMP/work.json"; exit 1; }
grep -q '"error":"degraded_to_manual"' "$TMP/work.json" || { echo "FAIL: expected degraded_to_manual in /api/work"; cat "$TMP/work.json"; exit 1; }
echo "ok   degraded pod returns /livez=200, /readyz=503 (mode=manual), /api/work=503 (degraded_to_manual)"

kill "$PF_PID" >/dev/null 2>&1 || true
PF_PID=""

# Verify in-cluster traffic to the Service is refused cleanly while degraded.
kubectl -n "$NS" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: svc-refusal-probe
  labels:
    org.profile: foundation
    org.owner: platform-foundation
    org.repo: foundation-cluster
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    fsGroup: 1000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: probe
      image: ${NODE_IMAGE}
      imagePullPolicy: IfNotPresent
      command:
        - node
        - --input-type=module
        - -e
        - |
          try {
            const res = await fetch("http://workload-resilience:80/api/work", { signal: AbortSignal.timeout(4000) });
            if (res.status === 503) {
              console.log("ok   Service returned 503 degraded_to_manual");
              process.exit(0);
            }
            console.error("FAIL: Service unexpectedly served HTTP", res.status);
            process.exit(1);
          } catch (err) {
            console.log("ok   Service refused traffic cleanly with 0 ready endpoints:", err.cause?.code || err.message);
            process.exit(0);
          }
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      resources:
        requests:
          cpu: 10m
          memory: 24Mi
        limits:
          cpu: 50m
          memory: 64Mi
EOF
kubectl -n "$NS" wait --for=jsonpath='{.status.phase}'=Succeeded pod/svc-refusal-probe --timeout=60s >/dev/null
kubectl -n "$NS" logs pod/svc-refusal-probe
kubectl -n "$NS" delete pod svc-refusal-probe --ignore-not-found >/dev/null

echo "==> Step 6 (Recovery): Restore backend dependency and verify helm test passes again"
kubectl -n "$NS" scale deploy/workload-resilience-backend --replicas=1 >/dev/null
kubectl -n "$NS" rollout status deploy/workload-resilience-backend --timeout=90s >/dev/null
for _ in $(seq 1 30); do
  ready="$(kubectl -n "$NS" get deploy workload-resilience -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0)"
  if [ "${ready:-0}" -ge 1 ]; then
    break
  fi
  sleep 2
done
test "${ready:-0}" -ge 1 || { echo "FAIL: workload-resilience did not recover after backend restore"; exit 1; }
helm test workload-resilience -n "$NS" --logs --timeout 2m
echo "ok   recovery verified after backend restore"

echo "hpa-failover-kind: ok"
