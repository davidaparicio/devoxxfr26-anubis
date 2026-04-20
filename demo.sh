#!/usr/bin/env bash
# Anubis demo — DevoxxFrance 2026
#
# Commands:
#   up         start anubis + nginx, wait for healthy
#   down       stop and remove containers
#   stage      open tmux session with shell + scrape + logs panes (recommended)
#   scrape     loop curl with a spoofed Mozilla UA — shows the challenge HTML
#   logs       tail anubis decisions: "<msg>  <path>  ←  <UA>"
#   robots     show Anubis's auto-generated /robots.txt (head + tail + UA count)
#   metrics    dump anubis_* Prometheus counters
#   reset      restart anubis between rehearsals (rotates challenge cookie)
#   reload     apply docker-compose.yml / botPolicy.yaml edits (force-recreate)
#   prefetch   pull + save images.tar for offline fallback (conference wifi)
#   help       print this block
#
# On-stage runbook (~5–7 min):
#   before  ./demo.sh prefetch           # one-time, the night before
#   0:00    ./demo.sh stage              # tmux: shell | scrape | logs
#   0:30    ./demo.sh up                 # in the shell pane
#   1:00    open http://localhost:8080   # private window — mascot → blog
#   2:30    [scrape + logs panes already showing the contrast]
#   4:30    ./demo.sh robots             # "this site officially refuses N AI crawlers"
#   5:30    ./demo.sh metrics            # optional Prometheus beat
#   6:30    ./demo.sh down
#
# Offline fallback: ./demo.sh prefetch then `docker load -i images.tar`.

set -euo pipefail

cd "$(dirname "$0")"

cmd="${1:-help}"

case "$cmd" in
  up)
    docker compose up -d
    echo "Waiting for anubis to become healthy..."
    for _ in $(seq 1 30); do
      status=$(docker compose ps --format json anubis 2>/dev/null | grep -o '"Health":"[^"]*"' | head -n1 || true)
      case "$status" in
        *healthy*) echo "anubis is healthy. Open http://localhost:8080"; exit 0 ;;
      esac
      sleep 1
    done
    echo "Timed out waiting for health; check 'docker compose logs anubis'." >&2
    exit 1
    ;;

  scrape)
    # Anubis's default policy passes bare curl/* UAs through (sysadmin-friendly).
    # Real AI scrapers spoof a Mozilla UA to look like a browser — that's the
    # case Anubis is built to catch, so we spoof one here.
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
    echo "Anubis decisions (Ctrl-C to stop) — one line per request classified"
    echo "-------------------------------------------------------------------"
    docker compose logs -f --no-log-prefix anubis 2>&1 \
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

  reset)
    docker compose restart anubis
    echo "anubis restarted — challenge cookies rotated. Private-window your browser for the cleanest visual."
    ;;

  reload)
    # Force-recreate anubis so any docker-compose.yml env/volume edit takes
    # effect, and the bind-mounted botPolicy.yaml is re-read at startup.
    docker compose up -d --force-recreate anubis
    echo "Waiting for anubis to become healthy..."
    for _ in $(seq 1 30); do
      status=$(docker compose ps --format json anubis 2>/dev/null | grep -o '"Health":"[^"]*"' | head -n1 || true)
      case "$status" in
        *healthy*) echo "anubis reloaded with current compose + policy."; exit 0 ;;
      esac
      sleep 1
    done
    echo "Timed out waiting for health; check 'docker compose logs anubis'." >&2
    exit 1
    ;;

  prefetch)
    docker pull ghcr.io/techarohq/anubis:latest
    docker pull nginx:alpine
    docker save ghcr.io/techarohq/anubis:latest nginx:alpine -o images.tar
    echo "Saved images.tar ($(du -h images.tar | cut -f1)). On an offline laptop: docker load -i images.tar"
    ;;

  stage)
    if ! command -v tmux >/dev/null; then
      echo "tmux not found. Install it, or run these in three terminals manually:" >&2
      echo "  1)  ./demo.sh up          (then leave free for commands)" >&2
      echo "  2)  ./demo.sh scrape" >&2
      echo "  3)  ./demo.sh logs" >&2
      exit 1
    fi
    session=anubis-demo
    tmux kill-session -t "$session" 2>/dev/null || true
    here="$(pwd)"
    # Layout:
    #   ┌────────────────┬──────────────┐
    #   │ shell (cmds)   │  logs (tail) │
    #   ├────────────────┤              │
    #   │ scrape loop    │              │
    #   └────────────────┴──────────────┘
    tmux new-session  -d -s "$session" -c "$here" -x 220 -y 50
    tmux split-window -h -t "$session:0" -c "$here"
    tmux split-window -v -t "$session:0.0" -c "$here"
    tmux send-keys -t "$session:0.1" './demo.sh scrape' C-m
    tmux send-keys -t "$session:0.2" './demo.sh logs'   C-m
    tmux select-pane -t "$session:0.0"
    tmux send-keys -t "$session:0.0" 'echo "Top-left pane: run ./demo.sh up, then open http://localhost:8080"' C-m
    tmux attach -t "$session"
    ;;

  down)
    docker compose down
    ;;

  help|*)
    sed -n '2,27p' "$0"
    ;;
esac
