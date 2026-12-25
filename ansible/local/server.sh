#!/usr/bin/env bash
# A disposable local server for inventories/local.
#   up      start it (created on the first run) and wait for SSH
#   ssh     open a shell, or run a command; also takes ssh options, e.g. -N -L 3002:127.0.0.1:3002
#   stop    stop it, keeping its data
#   rm      remove it with everything deployed on it
set -euo pipefail
cd "$(dirname "$0")"

name=devops-stacks-local
port=22023       # also in inventories/local/hosts.yml
state=.state     # SSH key and known_hosts of this server only (git-ignored)

up() {
  mkdir -p "$state" && chmod 700 "$state"
  [ -f "$state/ssh_key" ] || ssh-keygen -q -t ed25519 -N '' -C "$name" -f "$state/ssh_key"
  if docker container inspect "$name" >/dev/null 2>&1; then
    docker start "$name" >/dev/null
  else
    docker build -q -t "$name" . >/dev/null
    # privileged: it runs its own Docker daemon. SSH is reachable from this machine only.
    docker run -d --name "$name" --hostname "$name" --privileged --cgroupns=private \
      --tmpfs /run --tmpfs /tmp:exec -v /var/lib/docker -v /var/lib/containerd \
      -p "127.0.0.1:$port:22" "$name" >/dev/null
    docker exec -i "$name" sh -c \
      'install -o deploy -g deploy -m 0600 /dev/stdin /home/deploy/.ssh/authorized_keys' < "$state/ssh_key.pub"
  fi
  for _ in $(seq 30); do
    docker exec "$name" systemctl is-active -q ssh 2>/dev/null && break
    sleep 1
  done
  # Read from the container itself, so the host key check stays on.
  docker exec "$name" cat /etc/ssh/ssh_host_ed25519_key.pub \
    | awk -v port="$port" '{print "[127.0.0.1]:" port, $1, $2}' > "$state/known_hosts"
  echo "$name is up. Next: ansible-playbook -i inventories/local playbooks/bootstrap.yml"
}

case "${1:-}" in
  up) up ;;
  ssh)
    shift
    exec ssh -i "$state/ssh_key" -o IdentitiesOnly=yes -o UserKnownHostsFile="$state/known_hosts" \
      -p "$port" deploy@127.0.0.1 "$@"
    ;;
  stop) docker stop "$name" ;;
  rm) docker rm -f -v "$name" ;;
  *)
    echo "usage: $0 up|ssh|stop|rm" >&2
    exit 2
    ;;
esac
