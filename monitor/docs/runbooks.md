# Resource alert runbook

Each alert in `config/prometheus/rules/node.yml` and `containers.yml` has a `runbook` annotation pointing
to a section here (section name = alertname). The commands below run on the VM and are read-only unless stated otherwise.

**Severity conventions**
- `critical`: act now. Users are affected or will be within hours. Telegram repeats every 1h.
- `warning`: act during working hours. This is a trend that becomes an incident if ignored. Repeats every 4h.
- The 2 levels of an alert share one alertname. When the critical level fires, Alertmanager inhibits the warning level of
  the same target (host, mountpoint, interface or container).
- Current thresholds are a starting point, taken from the node-exporter mixin. After 2–4 weeks of real baseline, adjust
  them and re-run `promtool test rules` (README).

Before acting: open the dashboard named in the `dashboard` annotation (Grafana > Monitor), and set the time
range to cover when the alert started.

---

## HostDiskFillingUp
**Meaning:** at the write rate of the last 6h, the disk will be full within 24h (warning) or 4h (critical).
This alert is based on write rate, not on % used.

**Check**
```bash
df -h <mountpoint>
sudo du -xh --max-depth=2 <mountpoint> 2>/dev/null | sort -rh | head -20
docker system df -v | head -40
```
**Fix**
- Stack volumes (`/var/lib/docker/volumes/monitor_*`):
  - Prometheus: reduce `PROM_RETENTION_TIME`/`PROM_RETENTION_SIZE`.
  - Loki: reduce `retention_period`, then find which service logs too much (Logs dashboard).
  - Tempo: reduce `block_retention`.
- Docker json-file logs: limited to 10m×5 for this stack. Re-check the other containers on the host.
- Old images or build cache: use `docker image prune` / `docker builder prune`. These are deletions,
  review the list first.
- Do not delete volumes without a backup.

## HostDiskAlmostFull
**Meaning:** free space is below 10% (warning) or below 5% (critical), whether or not the disk is growing. At 0,
Prometheus, Loki and Tempo stop writing and monitoring data is lost.

**Check and fix:** same as HostDiskFillingUp. If the used space is legitimate, expand the disk.

## HostInodesAlmostExhausted
**Meaning:** nearly out of inodes, usually because of very many small files. Bytes are still free but
no new files can be created.

**Check**
```bash
df -i <mountpoint>
sudo find <mountpoint> -xdev -type f | cut -d/ -f2-4 | sort | uniq -c | sort -rn | head
```
**Fix:** clean up the directories holding many files, for example caches, sessions or temporary chunks.

## HostFilesystemReadOnly
**Meaning:** the kernel remounted the filesystem read-only, usually after an I/O error. All writes fail.

**Check**
```bash
sudo dmesg -T | grep -iE 'I/O error|EXT4-fs error|XFS|remount' | tail -20
mount | grep ' ro,'
```
**Fix:** notify the infrastructure or cloud owner, because the disk may be failing. Do not run `fsck` on a
mounted filesystem. Plan a reboot or a disk replacement.

## HostFilesystemDeviceError
**Meaning:** node-exporter cannot `stat` the mountpoint, so the disk alerts do not see this mount.

**Check:** `mount`, `ls <mountpoint>`. Look for a hung NFS mount, or a mount that was removed while the
node-exporter container still holds it (`rslave`).

## HostIoSaturated
**Meaning:** PSI io full is above 10%, meaning at times all tasks have to wait for the disk. The system is slow even though CPU
and RAM are idle.

**Check**
```bash
cat /proc/pressure/io
iostat -xz 5 3            # %util, await (sysstat package)
sudo iotop -oPa -d 5 -n 3
```
**Fix:** find the process writing heavily, for example Prometheus/Loki compaction, a backup or a database. Move heavy
jobs to off-peak hours, or raise the disk IOPS.

## HostMemoryLow
**Meaning:** available RAM is below 10% (warning) or below 5% (critical). At critical, the OOM killer is about to run.

**Check**
```bash
free -h
docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.MemPerc}}' | sort -k2 -h
ps -eo pid,comm,rss --sort=-rss | head
```
**Fix:**
- Set or lower `mem_limit` for the container using the most RAM. This stack already has `*_MEMORY` in `.env`.
- Restart the leaking container (record the evidence before restarting).
- If the load is real, add RAM to the VM.

## HostMemoryPressure
**Meaning:** PSI memory full is above 5%, meaning tasks are waiting for the kernel to reclaim memory. This is a real
slowness signal that appears before OOM. This section also covers `HostSwapAlmostFull`.

**Check:** `cat /proc/pressure/memory`, `vmstat 5 3` (non-zero `si`/`so` columns mean swapping). Then
proceed as for HostMemoryLow.

## HostOomKill
**Meaning:** the kernel killed a process because it ran out of RAM.

**Check**
```bash
sudo dmesg -T | grep -iE 'killed process|oom' | tail
```
The Containers dashboard, OOM panel, shows which container was killed. If the container was killed for hitting
its own `mem_limit`, see also ContainerOomKilled.

## HostCpuHighUtilisation
**Meaning:** CPU is busy above 90% for 30 minutes. This is only a warning, because a busy CPU with no task
waiting hurts nobody. If HostCpuSaturated also fires, users are already slowed down.

**Check:** `top -o %CPU`, `docker stats --no-stream`, Containers dashboard (CPU panel).

**Fix:**
- Find the container eating CPU and set `cpus` for it.
- Check cardinality: Prometheus uses a lot of CPU when the series count is large.
- If the load is real, add vCPUs.

## HostCpuSaturated
**Meaning:** PSI cpu some is above 50%, meaning for more than half the time some task is queued waiting for CPU. Latency
increases.

**Check:** `cat /proc/pressure/cpu`, `uptime` (load vs vCPU count), `top`.

**Fix:** same as HostCpuHighUtilisation.

## HostCpuStealHigh
**Meaning:** the hypervisor takes more than 10% of the VM's CPU for other tenants (noisy neighbour), or the VM is a
burstable type that has run out of credits.

**Check:** the `st` column in `top`/`vmstat 5 3`. Check CPU credits in the cloud console.

**Fix:** switch to a non-burstable instance type, or notify the provider.

## HostFileDescriptorsAlmostExhausted
**Meaning:** the kernel-wide file descriptor count (`fs.file-max`) is above 70% or 90% used. When exhausted, all
new connections and all file opens fail.

**Check**
```bash
cat /proc/sys/fs/file-nr
for p in /proc/[0-9]*; do echo "$(sudo ls $p/fd 2>/dev/null | wc -l) $(cat $p/comm 2>/dev/null)"; done | sort -rn | head
```
**Fix:** find the process leaking connections or files. Only raise `fs.file-max` after the cause is
understood. This is a system configuration change and needs approval.

## HostConntrackAlmostFull
**Meaning:** the conntrack table is more than 75% used. When full, the kernel silently drops new connections. Docker NAT and
OpenResty both use this table.

**Check:** `sudo conntrack -C` or `cat /proc/sys/net/netfilter/nf_conntrack_count`, `ss -s`.

**Fix:** check for a connection spike or an attack (Gateway dashboard). Only raise
`nf_conntrack_max` after the cause is understood, and it needs approval.

## HostNetworkErrors
**Meaning:** more than 1% of packets on an interface have errors, for 30 minutes.

**Check:** `ip -s link show <device>`, `ethtool -S <device> | grep -i err`.

**Fix:** usually a driver, MTU or cloud network infrastructure problem. Notify the infrastructure owner.

## HostClockSkew
**Meaning:** the clock is off by more than 50ms or not NTP-synchronised. This breaks TLS, makes Loki reject logs
as "too old/new" and skews alert timing.

**Check:** `timedatectl`, `chronyc tracking` (or `systemctl status systemd-timesyncd`).

**Fix:** enable or repair NTP. This is a system change and needs approval.

---

## ContainerRestarting
**Meaning:** the container restarted 2 or more times (warning) or 5 or more times (critical) in 15 minutes, i.e. it is in a
crash loop.

**Check**
```bash
docker ps -a --filter name=<name> --format '{{.Status}}'
docker inspect <name> --format '{{.State.ExitCode}} {{.State.OOMKilled}} {{.State.Error}}'
docker logs --tail 100 <name>
```
Logs dashboard: filter by `container=<name>`.

**Fix:**
- Exit code 137 with `OOMKilled=true`: see ContainerOomKilled.
- Exit code 1: app or config error. If it started after a deploy, roll back to the previous tag.

## ContainerOomKilled
**Meaning:** the container hit `mem_limit` and was killed by the kernel.

**Check:** Containers dashboard, memory vs limit panel. See whether RAM grows gradually (leak) or jumps
suddenly (spike).

**Fix:** if the load is real, raise `mem_limit`. If RAM keeps growing without stopping, it is a leak: notify the
app owner and take a heap profile if available.

## ContainerMemoryNearLimit
**Meaning:** the working set is above 90% (warning) or above 97% (critical) of `mem_limit`. The next step
is an OOM kill. The alert only exists for containers that have a limit set.

**Fix:** same as ContainerOomKilled, but do it before the container is killed.

## ContainerCpuThrottled
**Meaning:** the container was throttled in more than 25% of CFS periods because it hit the `cpus` limit. Requests slow down
even though the host still has idle CPU.

**Check:** Containers dashboard, throttling and CPU vs limit panels.

**Fix:** raise `cpus`, or find the hot code causing the load. For runtimes with a GC (JVM, Go), set the thread count to match the
limit, for example `GOMAXPROCS`.
