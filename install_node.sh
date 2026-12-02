#!/usr/bin/env bash
# Node setup:  bash install_node.sh <BOT_URL> <TOKEN> [auto|kvm|lxd|docker|lxc]
#   BOT_URL = the bot's Cloudflare address, e.g. https://bot.yourdomain.com
#             (same-machine test: localhost:8765 or <ip>:8765)
#   TYPE    = what the VPS on this node are made of. Default auto = DETECT what this server supports and
#             use the best one:  kvm (real VMs) > lxd > docker > lxc.  KVM not possible -> LXD/Docker/LXC.
# The node connects OUT to the bot - no IP, no port, no firewall rule needed on this server.
# Everything needed (Docker / LXD / LXC, the bridge, all OS images) is installed automatically.
set -e
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
PANEL="${1:?usage: bash install_node.sh <BOT_URL> <TOKEN> [auto|kvm|lxd|docker|lxc]}"
TOKEN="${2:?usage: bash install_node.sh <BOT_URL> <TOKEN> [auto|kvm|lxd|docker|lxc]}"
TYPE="$(echo "${3:-auto}" | tr 'A-Z' 'a-z')"
case "$TYPE" in auto|kvm|lxd|docker|lxc) ;; *) echo "TYPE must be auto, kvm, lxd, docker or lxc"; exit 1;; esac
cd "$(cd "$(dirname "$0")" && pwd)"
DIR="$(pwd)"
export DEBIAN_FRONTEND=noninteractive
export PATH="$PATH:/snap/bin"

if [ "$TYPE" = auto ]; then
  command -v python3 >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq python3; } >/dev/null 2>&1 || true
  echo "Detecting what this server supports..."
  python3 "$DIR/detect.py" --report || true
  TYPE="$(python3 "$DIR/detect.py" 2>/dev/null | tail -1)"
  case "$TYPE" in kvm|lxd|docker|lxc) ;; *) TYPE=docker;; esac
  echo "=> node type auto-detected: $TYPE"
fi

if [ "$TYPE" = docker ]; then
  # ---- Docker node: the agent itself runs in a container and creates sibling containers
  # guard: this must run on the MAIN machine, never inside a VPS
  if [ -f /.dockerenv ] && ! command -v docker >/dev/null 2>&1 && case "$(hostname)" in vps-*) true;; *) false;; esac; then
    echo "ERROR: you are inside a VPS ($(hostname)), not on the node machine. Run this on the main machine (exit first)."; exit 1
  fi
  if ! command -v docker >/dev/null 2>&1; then
    echo "Docker not found - installing it (get.docker.com)..."
    curl -fsSL https://get.docker.com | sh
  else
    echo "Docker already installed ($(docker --version 2>/dev/null)) - not touching it."
  fi
  systemctl enable --now docker >/dev/null 2>&1 || true
  # kernel bits the VPS need for Docker inside them (best effort)
  for m in overlay br_netfilter ip_tables iptable_nat iptable_filter nf_nat veth; do modprobe "$m" >/dev/null 2>&1 || true; done
  printf 'overlay\nbr_netfilter\nip_tables\niptable_nat\nveth\n' > /etc/modules-load.d/legacy-vps.conf 2>/dev/null || true
  sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
  if docker compose version >/dev/null 2>&1; then DC="docker compose"
  elif command -v docker-compose >/dev/null 2>&1; then DC="docker-compose"
  else
    echo "docker compose missing - installing it..."
    apt-get update -qq >/dev/null 2>&1 || true
    apt-get install -y -qq docker-compose-plugin >/dev/null 2>&1 \
      || apt-get install -y -qq docker-compose-v2 >/dev/null 2>&1 \
      || apt-get install -y -qq docker-compose >/dev/null 2>&1 || true
    if ! docker compose version >/dev/null 2>&1 && ! command -v docker-compose >/dev/null 2>&1; then
      ARCH="$(uname -m)"; mkdir -p /usr/local/lib/docker/cli-plugins
      curl -fsSL "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$ARCH" -o /usr/local/lib/docker/cli-plugins/docker-compose \
        && chmod +x /usr/local/lib/docker/cli-plugins/docker-compose || true
    fi
    if docker compose version >/dev/null 2>&1; then DC="docker compose"
    elif command -v docker-compose >/dev/null 2>&1; then DC="docker-compose"
    else echo "could not install docker compose - install the compose plugin and run this again"; exit 1; fi
  fi
  # a node that used to run natively must not keep a second link to the bot
  systemctl disable --now legacy-vps-node >/dev/null 2>&1 || true
  umask 077
  printf 'TOKEN=%s\nPANEL_URL=%s\nNODE_TYPE=docker\n' "$TOKEN" "$PANEL" > .env
  $DC up -d --build
  echo "Docker node agent started - it connects to $PANEL by itself. Logs: (cd $DIR && $DC logs -f)"
  # ---- the node builds the systemd + Docker image of EVERY OS now (ubuntu22 / ubuntu24 / debian11 / debian12).
  # Wait here so you can see it finish; VPS can be created as soon as the OS you want says ready.
  if [ "${SKIP_IMAGE_WAIT:-0}" != 1 ]; then
    echo "Building the VPS images (Docker + systemd inside), 3-5 min per OS the first time. Ctrl+C is safe: it keeps building."
    for i in $(seq 1 180); do
      L="$(docker logs lb-node 2>&1 | grep -E '^(image .* (ready|pre-build failed)|images done)' || true)"
      echo "$L" | grep -q '^images done' && break
      printf '  ... %s ready so far (%ss)\n' "$(echo "$L" | grep -c ' ready')" "$((i*10))"
      sleep 10
    done
    docker logs lb-node 2>&1 | grep -E '^(image .* (ready|pre-build failed)|images done)' || true
    docker images | grep '^lb-vps' || true
    echo "Check everything on this node with:  bash $DIR/selftest.sh"
  fi
else
  # ---- KVM / LXD / LXC node: runs natively (needs the host's tools); the agent installs KVM/libvirt, LXD or LXC itself
  apt-get update -qq && apt-get install -y -qq python3-venv python3-pip iptables curl
  python3 -m venv "$DIR/venv"
  "$DIR/venv/bin/pip" install -q aiohttp
  docker rm -f lb-node >/dev/null 2>&1 || true
  umask 077
  cat > /etc/systemd/system/legacy-vps-node.service <<UNIT
[Unit]
Description=Legacy VPS node agent ($TYPE)
After=network-online.target snap.lxd.daemon.service lxc-net.service libvirtd.service
Wants=network-online.target

[Service]
WorkingDirectory=$DIR
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin
Environment=PYTHONUNBUFFERED=1
Environment=TOKEN=$TOKEN
Environment=PANEL_URL=$PANEL
Environment=NODE_TYPE=$TYPE
ExecStart=$DIR/venv/bin/python $DIR/agent.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
  chmod 600 /etc/systemd/system/legacy-vps-node.service
  systemctl daemon-reload
  systemctl enable --now legacy-vps-node
  echo "$TYPE node agent started - it connects to $PANEL by itself. Logs: journalctl -u legacy-vps-node -f"
fi
echo "In Discord the node shows 🟢 online within a few seconds (check /node-list or press 🔌 Connect the node)."
