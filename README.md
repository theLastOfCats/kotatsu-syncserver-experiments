# Kotatsu Syncserver Experiments

Six experimental ports of the [Kotatsu Android reader’s sync server](https://github.com/theLastOfCats/kotatsu-syncserver): **Go, C# / ASP.NET Core, Kotlin / Ktor, Rust / Axum, Crystal, and Elixir**. They implement the same HTTP routes for accounts, reading history, favourites and categories. Each port has its own storage schema and runs against SQLite or MySQL; database files are not interchangeable.

This project asks two questions: **How much faster or lighter can the sync server be without changing what the client sees?** And **how far can an AI coding agent get porting a real service across stacks?** The ports were built and optimized with AI assistance. We check the result against a running server: response snapshots, multi-device sync, account isolation, and password recovery through local SMTP. Compilation alone does not count as compatibility.

These are research and benchmarking implementations, **not official Kotatsu releases or production deployment recommendations**. Measurements compare implementations and configurations, not languages in isolation. JIT and AOT builds are reported separately.

## How the stacks compare

Benchmarks with refreshed port dependencies: four clients, 50 history and 50 favourite entries per account, medians of three trials. All columns come from the post-restart profile: the clients reuse their JWTs, with no registration, password hashing, or neighbouring import.

One favourites exchange is a GET plus a POST. RSS is sampled per process, not whole-system memory. All builds ran with the same API ceiling of 1,000 requests/s. These runs compare complete stacks, not individual languages or the effect of a dependency upgrade.

### SQLite

SQLite runs inside the application, so app RSS includes the database engine. There is no separate DB process.

| Stack and build | History update, ops/s ↑ | Update p95, ms ↓ | History replay, ops/s ↑ | Favourites exchanges/s ↑ | App idle RSS, MiB ↓ | App peak RSS, MiB ↓ |
|---|---:|---:|---:|---:|---:|---:|
| Go · `net/http` | 150.8 | 40.0 | 153.2 | 136.1 | 18.7 | 29.5 |
| C# · ASP.NET Core JIT | 121.1 | 87.1 | 121.7 | 105.7 | 80.9 | 121.2 |
| C# · ASP.NET Core NativeAOT | 135.8 | **7.7** | 135.7 | 117.7 | 41.1 | 61.2 |
| Kotlin · Ktor Netty JIT | 165.0 | 31.7 | 171.5 | 151.8 | 202.9 | 277.7 |
| Kotlin · Ktor Netty Native Image | 167.0 | 30.0 | 166.6 | 157.4 | 76.4 | 128.2 |
| Kotlin · Ktor CIO JIT | 165.0 | 30.3 | 172.2 | 157.0 | 206.5 | 267.5 |
| Kotlin · Ktor CIO Native Image | 168.3 | 29.6 | 169.2 | 159.5 | 66.5 | 115.7 |
| Rust · Axum | **181.1** | 22.4 | **179.4** | **163.4** | **10.2** | **13.5** |
| Crystal · `HTTP::Server` | 173.6 | 23.7 | 171.5 | 68.5 | 10.5 | 16.8 |
| Elixir · Plug/Bandit | 79.3 | 44.4 | 81.4 | 73.5 | 188.4 | 192.5 |

### MySQL 8.4.13

MySQL runs in a separate process. The original Ktor server is not a port and was measured on MariaDB instead; see the [reference results](bench/README.md#original-ktor-reference-on-mariadb).

| Stack and build | History update, ops/s ↑ | Update p95, ms ↓ | History replay, ops/s ↑ | Favourites exchanges/s ↑ | App idle RSS, MiB ↓ | App peak RSS, MiB ↓ | DB peak RSS, MiB ↓ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Go · `net/http` | 121.5 | 44.6 | 122.5 | 106.3 | 18.0 | 25.9 | 473.2 |
| C# · ASP.NET Core JIT | 213.5 | 28.0 | 227.9 | 170.6 | 101.8 | 141.1 | 475.1 |
| C# · ASP.NET Core NativeAOT | **223.8** | **22.7** | 229.1 | 217.3 | 51.8 | 84.2 | 477.2 |
| Kotlin · Ktor Netty JIT | 196.7 | 27.9 | 222.4 | 174.9 | 225.6 | 436.1 | 470.4 |
| Kotlin · Ktor Netty Native Image | 220.2 | 25.3 | 226.3 | 159.7 | 81.5 | 133.3 | 470.4 |
| Kotlin · Ktor CIO JIT | 197.5 | 25.7 | 220.9 | 176.6 | 171.6 | 280.0 | 470.4 |
| Kotlin · Ktor CIO Native Image | 219.3 | 25.3 | 227.9 | 183.8 | 72.6 | 121.5 | 470.4 |
| Rust · Axum | 213.0 | 25.8 | **229.2** | **222.5** | **9.2** | **13.2** | 484.8 |
| Crystal · `HTTP::Server` | 178.6 | 30.4 | 165.3 | 64.6 | 14.8 | 23.5 | 476.5 |
| Elixir · Plug/Bandit | 120.1 | 44.6 | 140.7 | 110.6 | 190.2 | 205.8 | 483.5 |

[All 60 trials](bench/results/current-stacks-memory-four.jsonl) · [Dependency versions and reproduction](bench/README.md#current-port-comparison)

## Deployment size and startup

Linux x86-64 release outputs. Payload means the full as-built application, including sidecars and assets for other platforms, before compression and without debug symbol files. A JIT entrypoint is a launcher, not a self-contained app. Startup figures are medians of seven runs per cell, from process spawn to `200 Alive` on SQLite.

| Stack and build | Entrypoint | App payload, MiB ↓ | New DB · 1 core, ms ↓ | Restart · 1 core, ms ↓ | New DB · 4 cores, ms ↓ | Restart · 4 cores, ms ↓ | Restart RSS · 1 core, MiB ↓ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Go · `net/http` | 20.2 MiB | 20.2 | 74.5 | 3.9 | 76.8 | **3.9** | 18.6 |
| C# · ASP.NET Core JIT | 31.5 KiB | 54.9 | 244.4 | 163.6 | 238.9 | 163.0 | 78.6 |
| C# · ASP.NET Core NativeAOT | 21.8 MiB | 23.2 | 99.6 | 20.1 | 101.9 | 24.3 | 42.6 |
| Kotlin · Ktor Netty JIT | 12.4 KiB | 53.3 | 1,344.5 | 1,301.6 | 605.8 | 557.5 | 264.8 |
| Kotlin · Ktor Netty Native Image | 85.6 MiB | 85.6 | **69.4** | 27.5 | 69.1 | 28.5 | 77.2 |
| Kotlin · Ktor CIO JIT | 11.0 KiB | 37.4 | 1,055.3 | 1,003.1 | 487.4 | 442.0 | 237.2 |
| Kotlin · Ktor CIO Native Image | 77.6 MiB | 77.6 | 69.8 | 24.6 | **67.6** | 24.6 | 66.6 |
| Rust · Axum | 13.6 MiB | 13.6 | 84.0 | **2.8** | 79.8 | **3.9** | **10.2** |
| Crystal · `HTTP::Server` | 5.0 MiB | **5.0** | 79.9 | 4.9 | 77.5 | 3.9 | 10.5 |
| Elixir · Plug/Bandit | 5.4 KiB | 67.6 | 519.8 | 483.7 | 392.7 | 345.4 | 185.2 |

The installed .NET 11 shared frameworks and hostfxr add **106.3 MiB** for C# JIT. The full GraalVM 25 installation used by Kotlin JIT adds **855.0 MiB**, including JDK tools; it is not a minimal JVM image. Neither is counted in app payload, and system libraries are excluded from all rows.

On one core, an initialized SQLite database let Go, Axum and Crystal restart in about 3–5 ms. Creating the schema took much longer. Kotlin Native Image traded a larger payload for much faster startup than its JIT builds. Startup uses host page caches as-is and does not measure a cold machine boot or an external database.

[1-core trials](bench/results/platform-startup-1core.jsonl) · [4-core trials](bench/results/platform-startup-4core.jsonl) · [Methodology](bench/README.md#deployment-and-cpu-scaling)

## Scaling from one to four cores

Four clients with 200 history and 200 favourite entries each, after process restart, with three trials per build, database and core count. Only the app's CPU affinity changes. SQLite runs inside the app; MySQL and the client each keep two dedicated cores. One core of a Ryzen 7 7800X3D does not model a VPS's CPU quota, shared host or disk.

The throughput columns and p99 are for history updates. Speedup is 4-core throughput divided by 1-core throughput; efficiency divides speedup by four. App CPU per timed operation covers all three sync phases, including amortized warmup and readbacks, but excludes MySQL CPU and password hashing. The fixed four-client profile does not establish saturation or identify what limits scale-up.

### SQLite

| Stack and build | 1 core, ops/s ↑ | 2 cores, ops/s ↑ | 4 cores, ops/s ↑ | 4-core speedup ↑ | 4-core efficiency ↑ | Update p99 1 → 4, ms ↓ | App CPU 1 → 4, ms/op ↓ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Go · `net/http` | 85.0 | 96.3 | 99.4 | 1.17× | 29% | 137.6 → 77.2 | 8.84 → 10.12 |
| C# · ASP.NET Core JIT | 64.2 | 66.6 | 67.7 | 1.05× | 26% | 417.5 → 848.0 | 13.80 → 13.82 |
| C# · ASP.NET Core NativeAOT | 75.1 | 77.6 | 81.9 | 1.09× | 27% | 352.8 → 743.0 | 9.78 → 10.16 |
| Kotlin · Ktor Netty JIT | 113.1 | 133.9 | 145.7 | 1.29× | 32% | 54.3 → 41.0 | 9.02 → 10.01 |
| Kotlin · Ktor Netty Native Image | 117.5 | 124.0 | 130.0 | 1.11× | 28% | 49.9 → 51.0 | 5.37 → 5.72 |
| Kotlin · Ktor CIO JIT | 103.2 | 128.7 | 145.3 | 1.41× | 35% | 86.5 → 40.0 | 9.12 → 10.35 |
| Kotlin · Ktor CIO Native Image | 116.1 | 127.4 | 129.7 | 1.12× | 28% | 57.8 → 46.8 | 5.33 → 5.88 |
| Rust · Axum | 153.5 | 156.6 | 160.5 | 1.05× | 26% | 30.4 → 29.0 | 2.70 → 3.23 |
| Crystal · `HTTP::Server` | 136.9 | 139.1 | 135.8 | 0.99× | 25% | 34.2 → 38.6 | 3.75 → 4.20 |
| Elixir · Plug/Bandit | 12.5 | 29.6 | 30.3 | 2.41× | 60% | 3419.7 → 1473.3 | 92.53 → 65.42 |

### MySQL 8.4.13

| Stack and build | 1 core, ops/s ↑ | 2 cores, ops/s ↑ | 4 cores, ops/s ↑ | 4-core speedup ↑ | 4-core efficiency ↑ | Update p99 1 → 4, ms ↓ | App CPU 1 → 4, ms/op ↓ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Go · `net/http` | 56.8 | 64.9 | 66.0 | 1.16× | 29% | 87.0 → 80.2 | 12.82 → 15.18 |
| C# · ASP.NET Core JIT | 85.2 | 101.7 | 134.1 | 1.57× | 39% | 84.8 → 42.2 | 7.92 → 6.53 |
| C# · ASP.NET Core NativeAOT | 113.8 | 138.8 | 179.4 | 1.58× | 39% | 70.3 → 36.0 | 2.45 → 2.84 |
| Kotlin · Ktor Netty JIT | 113.0 | 144.9 | 157.3 | 1.39× | 35% | 55.0 → 42.8 | 10.48 → 11.33 |
| Kotlin · Ktor Netty Native Image | 109.4 | 115.7 | 130.9 | 1.20× | 30% | 51.2 → 40.4 | 10.57 → 11.20 |
| Kotlin · Ktor CIO JIT | 113.7 | 151.3 | 177.0 | 1.56× | 39% | 52.9 → 35.4 | 10.69 → 11.68 |
| Kotlin · Ktor CIO Native Image | 110.4 | 123.7 | 133.2 | 1.21× | 30% | 52.3 → 40.8 | 10.53 → 11.14 |
| Rust · Axum | 211.9 | 220.5 | 228.4 | 1.08× | 27% | 34.9 → 31.1 | 1.78 → 2.08 |
| Crystal · `HTTP::Server` | 91.0 | 92.7 | 94.9 | 1.04× | 26% | 55.8 → 56.4 | 9.15 → 8.63 |
| Elixir · Plug/Bandit | 54.9 | 60.7 | 65.5 | 1.19× | 30% | 98.0 → 72.7 | 21.22 → 37.34 |

- **For one core, compare absolute throughput first.** Axum had the highest history-update throughput on both databases at every core count. On one core its sampled app RSS peaked at a median of 14.2 MiB on SQLite, including the engine. A small speedup from a fast baseline is not necessarily a drawback.
- **Extra app cores helped the MySQL JIT builds most.** C# JIT grew 1.57×, C# NativeAOT 1.58× and Kotlin CIO JIT 1.56× from one to four cores. On SQLite no build except Elixir gained more than 1.41× in this workload; Elixir's 2.41× comes from the lowest one-core baseline (12.5 ops/s, p99 3.4 s) and still ends last at four cores.
- **Crystal used one HTTP scheduler thread.** The tested port leaves Crystal 1.22.3's [default execution context](https://github.com/crystal-lang/crystal/blob/1.22.3/src/fiber/execution_context.cr#L110-L141) at parallelism 1. Giving the process more CPUs did not give it more HTTP workers. The flat result describes this build, not a multi-worker Crystal server.
- **Tail latency can move independently of throughput.** Go's SQLite p99 roughly halved with more cores. Both C# builds saw SQLite p99 rise to about 0.85 s at four cores with the larger fixture, despite similar or higher throughput. That does not contradict the small-fixture p95 above; it is a different workload and percentile.

[All 180 trials, including RSS time series and MySQL CPU](bench/results/platform-scaling.jsonl) · [Methodology](bench/README.md#deployment-and-cpu-scaling)

### Crystal: raising the HTTP worker limit

A separate Crystal 1.22.3 build explicitly resized the default execution context with `Fiber::ExecutionContext.default.resize(Fiber::ExecutionContext.default_workers_count)`, so `CRYSTAL_WORKERS` set the maximum. All 24 trials used that same binary and the same four-client, 200-entry sync profile as above. Each row is the median of three trials. The published port still uses one HTTP scheduler thread.

| Database | App cores | Worker limit | History updates, ops/s ↑ | Update p99, ms ↓ | Favourites exchanges/s ↑ |
|---|---:|---:|---:|---:|---:|
| SQLite | 1 | 1 | 115.5 | 40.3 | 60.0 |
| SQLite | 4 | 1 | 114.4 | 39.9 | 51.3 |
| SQLite | 4 | 2 | 111.2 | 253.4 | 65.8 |
| SQLite | 4 | 4 | 112.6 | 245.8 | 66.1 |
| MySQL 8.4.13 | 1 | 1 | 84.3 | 60.3 | 48.4 |
| MySQL 8.4.13 | 4 | 1 | 85.1 | 60.9 | 49.2 |
| MySQL 8.4.13 | 4 | 2 | 86.4 | 60.5 | 48.8 |
| MySQL 8.4.13 | 4 | 4 | 86.8 | 59.9 | 48.9 |

At fixed four-core affinity, the higher limit did not produce a consistent gain in history throughput. On SQLite, going from a limit of one to four improved favourites throughput by 29% but made history p99 about 6× worse. Per-thread CPU samples showed a second HTTP scheduler in all six SQLite trials with a raised limit, but only one of six MySQL trials. No third or fourth scheduler registered CPU time. This tests raising the worker limit, not four continuously active workers. The trade-off did not justify changing the default for this workload.

[24 timed trials and per-thread CPU](bench/results/crystal-workers-a-b.jsonl) · [HTTP contracts with the limit set to four](bench/results/crystal-workers-verified.jsonl)

## Same Go backend, different databases

Separate experiment: the same Go binary, four clients and three trials per engine. All three ran with a 128 MiB database cache setting and durable standalone commits. SQLite is in-process and was not part of this experiment.

| Database | History update, ops/s ↑ | Update p95, ms ↓ | History replay, ops/s ↑ | Favourites exchanges/s ↑ | 500-row import, ms ↓ | App peak RSS, MiB ↓ | DB peak anon + shmem, MiB ↓ | DB peak incl. cache, MiB ↓ |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| MySQL 9.7.4 | 258.2 | 17.2 | 261.6 | 237.8 | 176.5 | 28.7 | 445.3 | 469.5 |
| MariaDB 12.3.3 | 259.8 | 16.6 | 262.6 | 254.4 | 170.5 | 24.0 | 124.8 | 163.2 |
| PostgreSQL 19.0 | 250.3 | 19.0 | 257.9 | 226.1 | **89.7** | 25.7 | **33.9** | **104.0** |

Speed comes from the load trials; memory comes from separate post-restart trials without registration or import. DB memory here is for the whole container (`anon + shmem` and `memory.current`), not the per-process RSS used above. PostgreSQL was an opt-in experiment, not a production storage option.

[Methodology](bench/README.md#one-go-backend-on-mysql-mariadb-and-postgresql) · [Load trials](bench/results/db-comparison-load-four.jsonl) · [Memory trials](bench/results/db-comparison-memory-four.jsonl)

## Try a port

From the repository root, with Go 1.26+ and the selected port’s toolchain installed:

```sh
./bench/build.sh tools go
export JWT_SECRET="$(openssl rand -hex 32)"
export PORT=8080 BASE_URL=http://127.0.0.1:8080
export DATABASE_DIALECT=sqlite DATABASE_PATH="$PWD/build/demo.sqlite"
./build/bench/go
```

In another terminal, `curl http://127.0.0.1:8080/` should return `Alive`. See [build and runtime instructions](bench/README.md#build-and-run) for the other ports, Kotlin’s Netty/CIO builds, NativeAOT and MySQL. Use a disposable database and keep the JWT secret stable across restarts if sessions should survive.

All six ports create Argon2id password hashes with the same cost profile. Use a fresh database for comparisons: the old C# PBKDF2 and Crystal bcrypt hashes are not accepted; existing accounts on those builds need a password reset. See [benchmark methodology](bench/README.md#common-argon2id-password-profile).

All six ports share the same [rate limits](bench/README.md#rate-limits). JWT sync uses only the shared API ceiling and never uses a password slot.

## Tests and results

- [HTTP contract](contract-tests/README.md): what the Android-facing scenarios cover and how to run them.
- [Benchmarks](bench/README.md): repeatable load and memory profiles, optimization A/B results, and raw JSONL. The post-restart memory profile excludes registration.
- [Opt-in experiments](experiments/README.md): run one Go backend on MySQL, MariaDB and PostgreSQL; reproduce the separately tested original Ktor variants.

Extracted from `kotatsu-syncserver` at `87bf921c86`. The original server is not included here. Distributed under the [GNU GPL v3](LICENSE).
