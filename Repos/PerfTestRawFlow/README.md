# Bet / Win raw flow — Redis-authoritative wallet with batched DB sync

Two endpoints, `POST /bet` and `POST /win`. Redis is the only store on the
request path and the only authority for a balance. Postgres is a downstream
ledger fed asynchronously in batches. **A wallet balance can never go below
zero.**

Currency is **NGN**; all amounts are integer **kobo** (100 kobo = ₦1).

Built for a **4 vCPU / 8 GB** Docker host, with a 6,000 txn/s target run and a
capacity run that finds the ceiling. Every resource limit, runtime setting and
replica count is an environment variable, so moving to a bigger server or
scaling out horizontally is configuration, not a code change.

---

## Why a balance cannot go negative

The guarantee does not come from a transaction, a lock or a retry loop. It comes
from the fact that the whole decision happens in one place that cannot be
interleaved.

```
POST /bet ──► one EVALSHA round trip ──► Redis Lua (atomic)
                                          ├─ read balance
                                          ├─ if balance < amount → refuse, write nothing
                                          ├─ DECRBY balance
                                          ├─ SET idem:<txn> = new balance   (replay guard)
                                          └─ XADD txs:<shard>               (journal)
```

Four independent layers, in order of how early they catch a problem:

1. **Atomicity.** The read, the guard, the decrement, the idempotency record and
   the journal append are a single Lua script. Redis runs it to completion
   before any other command, so there is no window between "is there enough?"
   and "take it" for a concurrent bet to slip into. 2,560 simultaneous bets
   against one wallet holding 100 bets' worth of funds settle as exactly 100
   applied and 2,460 refused — see `internal/wallet/wallet_test.go`.
2. **No transient dip.** A bet that cannot be covered never writes at all, so
   even a monitoring tool watching the key cannot observe a negative value. The
   script additionally rolls back and refuses if a post-decrement balance ever
   came out negative, which would mean something outside the script had touched
   the key.
3. **Database constraints.** `wallets.balance >= 0` and
   `transactions.balance_after >= 0` are `CHECK` constraints. A bug in the Lua
   path surfaces as a failed batch, never as a corrupted ledger.
4. **Reconciliation.** After every run, the ledger is replayed from zero and
   compared against both stores, and each wallet's `balance_after` chain is
   verified to move by exactly the transaction amount. A lost, duplicated or
   reordered transaction cannot pass that check.

All money is **integer minor units (kobo)**. There is no float anywhere in the
path, so a balance cannot drift by rounding.

---

## How the batch sync works

Every applied transaction is appended to one of `SHARDS` Redis streams inside
the same Lua call that moved the balance. A wallet always maps to the same
shard, so per-wallet ordering is preserved. One syncer worker per shard then:

1. `XREADGROUP` up to `BATCH_SIZE` entries, or whatever has arrived within
   `FLUSH_INTERVAL` (default 100ms);
2. `COPY` them into a session-local staging table;
3. `INSERT … SELECT … ON CONFLICT (txn_id) DO NOTHING` into `transactions`;
4. upsert `wallets.balance`, guarded by
   `WHERE EXCLUDED.last_seq > wallets.last_seq`, so out-of-order retries cannot
   move a balance backwards;
5. commit, and **only then** `XACK` + `XDEL`.

The streams are the durability boundary. An entry is deleted only after its
batch is committed, so a crash anywhere — API, syncer, or Postgres — replays
rather than loses. `XAUTOCLAIM` recovers entries a dead consumer was holding.
`ON CONFLICT DO NOTHING` plus the monotonic sequence make a replay a no-op.

In practice `FLUSH_INTERVAL` binds before `BATCH_SIZE` does: at 6k TPS over four
shards the syncer commits roughly 1,500 transactions per shard per second in
~128-row batches, which keeps sync lag near the flush interval. `BATCH_SIZE` is
the ceiling that protects Postgres during a backlog drain, not the usual batch
size.

---

## Running it

```bash
make perf                                  # 6k txn/s target run → reports/perf/
make max-tps                               # step up until the SLO breaks → reports/capacity/
```

`make perf` (that is `./scripts/run-perf.sh`) does the whole cycle: build, start
Redis and Postgres, seed wallets, start the API and syncer, sample container
CPU/memory, run k6, scrape the service counters, wait for the journal to drain,
reconcile, and write the report. It exits non-zero if the invariant was violated.

Each run type writes into its own directory, so a capacity run does not
overwrite the target run's report.

```bash
TARGET_TPS=8000 DURATION=120s make perf            # push harder
WALLETS=250000 make perf                           # bigger key space
PROFILE=deploy/profiles/8vcpu-16gb.env make perf   # a bigger host
APIS=4 SYNCERS=4 make up-scale                     # scale out behind a balancer
```

Other targets:

```bash
make up          # redis + postgres + api + syncer
make up-scale    # the same, behind HAProxy, with APIS/SYNCERS replicas
make seed        # provision wallets in both stores
make smoke       # one bet, one win, read the balance
make load        # just the load generator, against a running stack
make reconcile   # drain the journal and check the invariant
make report      # rebuild the report from whatever is in the report directory
make metrics     # print the api and syncer counters
make ps          # show the running containers
make down        # stop everything, drop the volumes
make test        # go tests (needs a redis on 127.0.0.1:6379)
```

Published host ports are `API_PORT` (8080), `SYNCER_PORT` (8081, metrics only),
`REDIS_PORT` (6380) and `PG_PORT` (55432). Redis and Postgres are published for
debugging only — nothing in the stack needs them — and default off the usual
ports so a local Redis or Postgres does not collide.

### Reports

Each run writes into `reports/perf/` or `reports/capacity/`:

| File | What it is |
|---|---|
| `report.md` / `report.html` | the readable report: verdict, throughput, capacity, latency, integrity, resource usage |
| `k6-summary.json` | achieved TPS, latency percentiles, outcome mix (target run) |
| `max-tps.json` | the per-step capacity table (capacity run) |
| `reconcile.json` | every integrity check with its observed value |
| `metrics.txt` / `metrics-syncer.txt` | the API's and the syncer's own counters, scraped at the end |
| `docker-stats.csv` | per-container CPU and memory samples taken during the run |

The report's verdict is `FAIL` on any balance violation or ledger mismatch,
regardless of how good the throughput looked.

> Running the load generator on the host under test costs real throughput. The
> `k6` container is deliberately **outside** the 4 vCPU service budget, and for
> a clean number it belongs on another machine:
> `k6 run -e BASE_URL=http://<host>:8080 -e TARGET_TPS=6000 loadtest/bet-win.js`

---

## API

### `POST /bet`

```json
{"txn_id": "r-1-b", "wallet_id": 42, "amount": 25000, "round_id": "r-1"}
```

`amount` is in kobo (25000 = ₦250.00) and must be a positive integer. `txn_id`
is the idempotency key.

| Status | `status` | Meaning |
|---|---|---|
| 200 | `applied` | balance debited |
| 200 | `duplicate` | this `txn_id` was already applied; the original balance is returned |
| 409 | `insufficient_funds` | refused, **balance untouched** — the invariant working |
| 404 | `wallet_not_found` | unknown wallet |
| 400 | `bad_request` | malformed body or non-positive amount |

```json
{"ok": true, "code": 0, "status": "applied", "balance": 9975000, "txn_id": "r-1-b"}
```

### `POST /win`

Same body and responses, minus `insufficient_funds` — a credit cannot break the
invariant.

### `GET /balance?wallet_id=42`, `GET /metrics`, `GET /healthz`

`/metrics` is Prometheus text format: request outcomes and the in-service Redis
apply latency summary. The syncer is a separate process with its own counters —
synced transaction and batch counts, journal backlog, sync lag — exposed on its
own `/metrics` at `SYNCER_PORT`. The report scrapes and merges both.

---

## Layout

```
cmd/app/                 the service — MODE=api | syncer | all
cmd/seed/                provisions wallets in both stores
cmd/reconcile/           the integrity gate; exits non-zero on a violation
cmd/report/              turns the run artefacts into report.md + report.html
internal/wallet/         the Lua scripts and the store wrapper — the invariant lives here
internal/syncer/         journal → Postgres, in batches
internal/httpapi/        fasthttp front end
internal/metrics/        lock-free counters and a latency histogram
db/init.sql              schema, CHECK constraints, the reconciliation view
deploy/redis.conf        noeviction + AOF everysec
deploy/haproxy.cfg       balancer for scaled API replicas
deploy/compose.scale.yml the horizontal-scale override
deploy/profiles/*.env    host sizing profiles (4/8/16 vCPU)
loadtest/bet-win.js      k6 target-rate scenario
loadtest/max-tps.js      k6 stepped capacity scenario
scripts/                 run-perf.sh, find-max-tps.sh, sample-stats.sh
```

### Key layout in Redis

```
w:<id>        STRING  authoritative balance, integer kobo
w:init:<id>   STRING  balance at seed time, for reconciliation
idem:<txn>    STRING  balance that txn produced, TTL 24h
txs:<shard>   STREAM  journal consumed by the syncer
```

---

## Sizing: one profile per host

Every limit lives in an env file, so a bigger server is a flag:

```bash
docker compose --env-file deploy/profiles/4vcpu-8gb.env   up -d   # default
docker compose --env-file deploy/profiles/8vcpu-16gb.env  up -d
docker compose --env-file deploy/profiles/16vcpu-32gb.env up -d
# or: PROFILE=deploy/profiles/8vcpu-16gb.env make perf
```

The 4 vCPU / 8 GB profile, which the defaults match:

| Service | vCPU | Memory | Why |
|---|---|---|---|
| `api` | 2.00 | 1 GB | two busy Go threads: JSON in, one Redis round trip, JSON out |
| `redis` | 0.80 | 1.5 GB | single-threaded; thousands of `EVALSHA`/s is inside its envelope |
| `postgres` | 0.70 | 2 GB | only sees a few large `COPY` batches per second |
| `syncer` | 0.50 | 512 MB | one worker per shard, mostly blocked on I/O |
| **total** | **4.00** | **5 GB** | leaves headroom for the Docker VM itself |

`GOMAXPROCS` is pinned per container to match the CPU limit. Without it the Go
runtime sees the host's cores, oversubscribes, and burns the quota on scheduler
churn rather than on work.

Redis runs `maxmemory-policy noeviction` on purpose: a balance must never be
evicted. If the cap is reached Redis refuses writes — a visible failure instead
of invented money.

The `k6` container is **not** part of that budget. Measuring a 4 vCPU service
with a generator squeezed into the same 4 vCPU measures the generator: an early
run of this stack reported 3,095 txn/s with k6 pinned at its cap while the API
sat at 10% of one core. Both k6 scenarios now measure and report generator
shortfall explicitly, so a harness limit can never be mistaken for a service
limit.

### Tuning knobs

| Env | Default | Effect |
|---|---|---|
| `SHARDS` | 4 | journal streams and syncer workers; must be ≥ syncer replicas |
| `BATCH_SIZE` | 2000 | ceiling on rows per `COPY`; protects Postgres during a drain |
| `FLUSH_INTERVAL` | 100ms | upper bound on sync lag, and what usually sets the batch size |
| `API_REDIS_POOL_SIZE` | 256 | must comfortably exceed in-flight requests |
| `IDEM_TTL` | 24h | how long a `txn_id` is remembered; also the replay window |
| `REDIS_IO_THREADS` | 1 | parallelises sockets only; Redis still executes on one thread |
| `TARGET_TPS` | 6000 | target-run load |
| `POOR_HIT` | 0.15 | share of bets aimed at near-empty wallets |
| `MIN_STAKE` / `MAX_STAKE` | 1000 / 50000 | stake range in kobo (₦10 – ₦500) |
| `START_BALANCE` | 10000000 | funded wallet balance in kobo (₦100,000) |
| `POOR_BALANCE` | 2000 | near-empty wallet balance in kobo (₦20) |
| `EXPECTED_ACCEPT` | 0.96 | assumed share of bets that land; only calibrates the generator's rate, never the reported result |

---

## Horizontal scale, by configuration

The API is stateless because the invariant is enforced in Redis, not in the
process. Scaling out is an override file plus `--scale`:

```bash
docker compose -f docker-compose.yml -f deploy/compose.scale.yml \
  --env-file deploy/profiles/16vcpu-32gb.env \
  up -d --scale api=4 --scale syncer=4

# or
APIS=4 SYNCERS=4 PROFILE=deploy/profiles/16vcpu-32gb.env make up-scale
```

`deploy/compose.scale.yml` does three things and changes no application code:

- removes the fixed host port from `api` and `syncer` — a published port can
  only be claimed by one replica;
- adds HAProxy on that port, which discovers replicas through Docker's embedded
  DNS (`server-template` + `resolvers`) while keeping upstream connections
  alive. Resolving the hostname per request, the usual nginx workaround, would
  cost a DNS lookup and a fresh connection on every bet;
- points the load generator at the balancer.

**Syncer replicas** share one Redis consumer group, so each journal entry is
delivered to exactly one replica, and each takes its consumer identity from its
own hostname — which is why `CONSUMER_NAME` is deliberately left unset in
compose. Two replicas reading the same shard can commit out of order relative to
each other; that is safe, because the ledger insert is keyed on `txn_id` and the
wallet upsert only moves forward by `last_seq`, so the converged state is the
same whatever order the batches land in. Keep `SHARDS` ≥ the syncer replica
count or replicas sit idle.

**What does not scale horizontally** is Redis: one instance is the ceiling, and
it is the component to watch. Above what a single instance can serve, shard by
wallet id into Redis Cluster — note that the balance key, the idempotency key
and the journal key would then need a common hash tag so they land in one slot
and the Lua script stays atomic.

**Observability when scaled.** The balancer exposes its own stats at
`:8404/lb/stats` and a Prometheus endpoint at `:8404/lb/metrics`. Syncer
counters are per-process, so `/syncer/metrics` through the balancer returns one
replica's share; a scaled deployment should scrape each replica directly
(Prometheus Docker service discovery) rather than read the merged figure in the
report. The run script prints a note when it detects more than one replica.
