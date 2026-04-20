#!/usr/bin/env bash
# Anubis demo — kind/kubernetes variant (DevoxxFrance 2026)
#
# Commands:
#   up         create kind cluster, build + load nginx image, apply manifests
#   down       delete the kind cluster (full teardown)
#   reload     rebuild nginx image, re-apply botPolicy.yaml, roll anubis pod
#   reset      roll anubis pod without rebuilding (rotates challenge cookie)
#   scrape     loop curl with spoofed Mozilla UA against http://localhost:8080/
#   logs       tail anubis decisions: "<msg>  <path>  ←  <UA>"
#   robots     show Anubis's auto-generated /robots.txt (head + tail + UA count)
#   metrics    dump anubis_* Prometheus counters from the NodePort
#   stage      tmux session: shell + scrape + logs panes
#   status     kubectl get pods,svc in the demo context
#   help       print this block
#
# Ports mapped from kind → host: 8080 (anubis) and 9090 (metrics).
# Make sure the docker-compose variant (./demo.sh) is down first: port clash.

set -euo pipefail

cd "$(dirname "$0")"

CLUSTER=anubis-demo
CTX=kind-${CLUSTER}
IMG=anubis-demo-nginx:local

kctl() { kubectl --context "$CTX" "$@"; }

ensure_no_compose() {
  if docker ps --filter name=anubis-anubis-1 --format '{{.Names}}' | grep -q anubis; then
    echo "docker-compose demo is running on the same ports. Stopping it first..." >&2
    docker compose down
  fi
}

wait_ready() {
  echo "Waiting for anubis pod to be ready..."
  kctl wait --for=condition=Available deploy/anubis --timeout=120s
  kctl wait --for=condition=Available deploy/nginx  --timeout=120s
}

apply_policy_cm() {
  kctl create configmap anubis-policy \
    --from-file=botPolicy.yaml=./botPolicy.yaml \
    --dry-run=client -o yaml | kctl apply -f -
}

bump_anubis_rev() {
  # Force a rolling restart so anubis re-reads the (possibly updated) ConfigMap.
  kctl patch deploy anubis --type=json \
    -p='[{"op":"replace","path":"/spec/template/metadata/annotations/demo~1policy-rev","value":"'"$(date +%s)"'"}]'
}

cmd="${1:-help}"

case "$cmd" in
  up)
    ensure_no_compose
    if ! kind get clusters | grep -qx "$CLUSTER"; then
      kind create cluster --name "$CLUSTER" --config k8s/kind-config.yaml
    fi
    echo "Building nginx image with baked-in www/..."
    docker build -f k8s/Dockerfile.nginx -t "$IMG" .
    kind load docker-image "$IMG" --name "$CLUSTER"
    apply_policy_cm
    kctl apply -f k8s/manifests.yaml
    wait_ready
    echo
    echo "Cluster ready. Open http://localhost:8080 (private window)."
    ;;

  down)
    kind delete cluster --name "$CLUSTER"
    ;;

  reload)
    echo "Rebuilding nginx image..."
    docker build -f k8s/Dockerfile.nginx -t "$IMG" .
    kind load docker-image "$IMG" --name "$CLUSTER"
    apply_policy_cm
    kctl apply -f k8s/manifests.yaml
    bump_anubis_rev
    kctl rollout restart deploy/nginx
    kctl rollout status  deploy/anubis --timeout=120s
    kctl rollout status  deploy/nginx  --timeout=120s
    echo "Reload done. Private-window your browser for fresh cookies."
    ;;

  reset)
    bump_anubis_rev
    kctl rollout status deploy/anubis --timeout=120s
    echo "anubis pod rolled — challenge cookies rotated."
    ;;

  scrape)
    ua='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'
    echo "Scraper loop (spoofed Mozilla UA) against http://localhost:8080/ — Ctrl-C to stop"
    echo "-------------------------------------------------------------------------------"
    while true; do
      printf '\n[%s] GET /\n' "$(date +%H:%M:%S)"
      curl -s -H "User-Agent: $ua" http://localhost:8080/ | head -c 400
      echo
      sleep 1
    done
    ;;

  logs)
    echo "Anubis decisions (Ctrl-C to stop)"
    echo "---------------------------------"
    kctl logs -f deploy/anubis 2>&1 \
      | grep --line-buffered -E '"level":"INFO".*"msg":"[^"]*(challenge|check passed|check failed|allow|deny)[^"]*"' \
      | sed -u -E 's/.*"msg":"([^"]*)".*"path":"([^"]*)".*"user_agent":"([^"]{0,60})[^"]*".*/\1  \2  ←  \3/'
    ;;

  metrics)
    curl -s http://localhost:9090/metrics | grep -E '^anubis_' | head -n 20
    ;;

  robots)
    body=$(curl -s http://localhost:8080/robots.txt)
    ua_count=$(printf '%s\n' "$body" | grep -c '^User-agent:')
    echo "────────── GET http://localhost:8080/robots.txt ──────────"
    printf '%s\n' "$body" | head -n 14
    echo "...  (${ua_count} User-agent entries total — full list snipped)  ..."
    printf '%s\n' "$body" | tail -n 5
    echo "──────────────────────────────────────────────────────────"
    echo "Anubis auto-generated this from botPolicy.yaml + its built-in AI crawler list."
    ;;

  status)
    kctl get pods,svc -o wide
    ;;

  stage)
    if ! command -v tmux >/dev/null; then
      echo "tmux not found. Run these in three terminals:" >&2
      echo "  1)  ./demo-k8s.sh up" >&2
      echo "  2)  ./demo-k8s.sh scrape" >&2
      echo "  3)  ./demo-k8s.sh logs" >&2
      exit 1
    fi
    session=anubis-k8s-demo
    tmux kill-session -t "$session" 2>/dev/null || true
    here="$(pwd)"
    tmux new-session  -d -s "$session" -c "$here" -x 220 -y 50
    tmux split-window -h -t "$session:0" -c "$here"
    tmux split-window -v -t "$session:0.0" -c "$here"
    tmux send-keys -t "$session:0.1" './demo-k8s.sh scrape' C-m
    tmux send-keys -t "$session:0.2" './demo-k8s.sh logs'   C-m
    tmux select-pane -t "$session:0.0"
    tmux send-keys -t "$session:0.0" 'echo "Top-left pane: run ./demo-k8s.sh up, then open http://localhost:8080"' C-m
    tmux attach -t "$session"
    ;;

  help|*)
    sed -n '2,19p' "$0"
    ;;
esac
