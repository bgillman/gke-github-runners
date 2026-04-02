# arc-runner-test

Validation repo for the GKE ARC (Actions Runner Controller) runner design.

## Runner Pools

| Scale Set | Node Pool | Machine | Min | Max | Use For |
|---|---|---|---|---|---|
| `runners-standard` | `np-runners-standard` | e2-standard-4 (4 vCPU / 16 GB) | 2 | 10 | General CI, always warm |
| `runners-cpu` | `np-runners-cpu` | c2-standard-8 (8 vCPU / 32 GB) | 0 | 20 | Builds, test suites, compilation |
| `runners-memory` | `np-runners-memory` | n2-highmem-8 (8 vCPU / 64 GB) | 0 | 10 | Docker builds, large artifacts |

## Workflows

| Workflow | Trigger | Purpose |
|---|---|---|
| `test-all-runners.yml` | Manual | Full smoke test — run this first after ARC deployment |
| `test-standard-runners.yml` | Push / Manual | Deep validation of `runners-standard` |
| `test-cpu-runners.yml` | Push / Manual | Deep validation of `runners-cpu` |
| `test-memory-runners.yml` | Push / Manual | Deep validation of `runners-memory` |

## Targeting runners in your workflows

```yaml
jobs:
  my-job:
    runs-on: runners-standard    # general / lightweight
    # runs-on: runners-cpu       # CPU-intensive
    # runs-on: runners-memory    # memory-intensive
```

## Expected startup times

- `runners-standard` — **~10 seconds** (always warm, 2 runners pre-registered)
- `runners-cpu` — **~2-4 minutes** on first run (scale-from-zero), instant after
- `runners-memory` — **~2-4 minutes** on first run (scale-from-zero), instant after
