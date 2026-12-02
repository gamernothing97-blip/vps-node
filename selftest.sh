#!/usr/bin/env bash
# Creates one real test VPS per OS on this node, checks systemd + Docker (hello-world) inside, deletes it.
# Usage (on the main machine, NOT inside a VPS):  bash selftest.sh [ubuntu22 ubuntu24 debian11 debian12]
set -e
docker ps --format '{{.Names}}' | grep -qx lb-node || { echo "lb-node is not running here - run install_node.sh first (on the main machine)"; exit 1; }
exec docker exec lb-node python /app/backends/docker_backend.py --selftest "$@"
