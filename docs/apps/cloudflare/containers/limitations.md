# Cloudflare Containers limitations

Cloudflare Containers has no autoscaling, runs only `linux/amd64` images, loses its disk on every restart, and takes ingress only through a Worker.

## Scaling

| Limitation                | Behavior                  | Workaround                    |
| ------------------------- | ------------------------- | ----------------------------- |
| **No autoscaling**        | Instances managed by hand | `getRandom()` over a pool     |
| **No load balancing**     | Random distribution only  | Custom routing logic          |
| **Manual instance count** | Fixed number of instances | `max_instances` in the config |

A fixed pool routes each request to a random instance:

```typescript
import { getRandom } from "@cloudflare/containers";

const INSTANCE_COUNT = 5;

export default {
  async fetch(request: Request, env: Env) {
    const container = getRandom(env.BACKEND, INSTANCE_COUNT);
    return container.fetch(request);
  },
};
```

The pool size can follow a load metric instead:

```typescript
export default {
  async fetch(request, env) {
    const metrics = await getMetrics();
    const instanceCount = Math.min(
      Math.ceil(metrics.qps / 100), // 100 QPS per instance
      50, // Max instances
    );
    return getRandom(env.BACKEND, instanceCount).fetch(request);
  },
};
```

## Resources

| Resource          | Limit                      | Notes                        |
| ----------------- | -------------------------- | ---------------------------- |
| **Instance size** | 4 vCPU, 12 GiB, 20 GB disk | [`standard-4`][types]        |
| **Architecture**  | `linux/amd64` only         | No ARM support               |
| **Max instances** | Account-limited            | Cloudflare raises on request |

The per-instance size cap is an account limit that Cloudflare raises on request.
A `ctx.container.start()` above it returns, and the container's `monitor()` then rejects with `Container exceeds account limits`.
The message names each exceeded field with its cap, as in `vcpu: 8 requested, no more than 4`.

A process can watch its own heap and shed caches before it reaches the instance's memory limit:

```javascript
setInterval(() => {
  const used = process.memoryUsage();
  console.log(`Memory: ${Math.round(used.heapUsed / 1024 / 1024)} MB`);
}, 30000);

if (process.memoryUsage().heapUsed > 0.8 * MAX_MEMORY) {
  clearCaches();
}
```

### Measured caps

The account behind the `vx` Wrangler login runs the published defaults.
Each cap below starts and reports its value inside the instance, and one step above it fails the account-limit check.

| Field        | Cap    | Inside the instance            |
| ------------ | ------ | ------------------------------ |
| `vcpu`       | 4      | `nproc` 4, `cpu.max` unlimited |
| `memoryMib`  | 12288  | cgroup `memory.max` 12 GiB     |
| `diskMb`     | 20000  | root filesystem 19531252 KiB   |
| `vcpu` floor | 0.0625 | lower values fail validation   |

`MemTotal` reads about 3 percent above the request.
Memory checks read cgroup `memory.max`, which holds the exact value.

## Storage

| Limitation                | Impact                      | Workaround               |
| ------------------------- | --------------------------- | ------------------------ |
| **Ephemeral disk**        | Data lost on sleep, restart | [DO storage or R2][s]    |
| **No persistent volumes** | No persistent disk mounts   | [R2 FUSE mount][r2]      |
| **DO storage limit**      | 10 GB per Durable Object    | Offload large data to R2 |

## Networking

| Limitation                    | Behavior                    | Workaround               |
| ----------------------------- | --------------------------- | ------------------------ |
| **No direct TCP/UDP**         | Proxied through the Worker  | HTTP or WebSocket        |
| **HTTP-only ingress**         | All traffic via the Worker  | None                     |
| **No container-to-container** | Isolated network namespaces | [Route via a Worker][ir] |

## Operations

| Limitation             | Impact                              | Mitigation           |
| ---------------------- | ----------------------------------- | -------------------- |
| **Log noise**          | Durable Object alarms add log lines | Dashboard filters    |
| **No dashboard links** | Worker-to-container link not shown  | None                 |
| **DO not co-located**  | Latency between DO and container    | None                 |
| **Cold start time**    | 2-3 seconds typical                 | [Smaller images][cs] |

## Fit

Workloads that need production-grade autoscaling, guaranteed SLAs, persistent disk, direct TCP or UDP ingress, or more than 12 GiB of memory do not fit the platform.
It suits development and testing, non-critical production workloads, and projects that tolerate breaking changes.

[cs]: ./cold-starts.md
[ir]: ./internal-routing.md
[r2]: ./r2-mount.md
[s]: ./storage.md
[types]: ./README.md#instance-types
