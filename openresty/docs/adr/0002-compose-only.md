# ADR 0002: Docker Compose only

Date: 2026-12-24 · Status: accepted

## Context

The gateway kept a second, hand-maintained copy of its config for a Helmfile release in `deploy/kubernetes/`.

## Decision

Keep Docker Compose as the only runtime here. `deploy/kubernetes/` and the `k8s-render`, `drift` and `clean` make
targets are removed. `deploy/compose/` keeps its path: the Ansible role `stack` runs that file.

## Consequences

- `config/` is the only config source.
- The Lua request metrics (`:9145`), alerts and SLO rules existed only in the removed release, so they are gone too.
