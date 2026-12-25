# A Debian "server" for trying the playbooks on a laptop: systemd + sshd, its own Docker inside. Never deploy it.
FROM debian:13
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates dbus iptables openssh-server procps python3 sudo systemd systemd-sysv \
 && rm -rf /var/lib/apt/lists/*
RUN useradd -m -s /bin/bash deploy \
 && echo 'deploy ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/deploy \
 && install -d -o deploy -g deploy -m 0700 /home/deploy/.ssh \
 && systemctl enable ssh
CMD ["/lib/systemd/systemd"]
