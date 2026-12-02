# Spike: the JDK AOT cache on a 0.5 vCPU task (slice 5, D7)

**Question.** Does a JDK AOT cache (Project Leyden, JEP 514/515), recorded by a training run in
the Dockerfile, make a service start meaningfully faster on the proof task size (0.5 vCPU,
1 GB)? D7 adopts it only if the gain is real there: faster start is faster scale-out.

**Setup.** `seat-inventory-service/Dockerfile.aot`: the production `Dockerfile`, plus one
build step that starts the application exactly as the entrypoint does, stops it once the
Spring context has refreshed (`-Dspring.context.exit=onRefresh`) and writes `app.aot`; the
entrypoint adds `-XX:AOTCache=app.aot`. Same base (`eclipse-temurin:26-jre`), layers and user.
Measured by Spring Boot's own line, `Started … in X seconds (process running for Y)`.

## What it took to load at all

1. **The GC is pinned in training and at run time** (`-XX:+UseSerialGC`). The JVM chooses G1
   on the build host and Serial in a container with under two CPUs; the cache holds
   GC-specific state.
2. **The training run gets the task's memory** (`-XX:MaxRAM=1g`), so the heap and the
   compressed-pointer layout match the task's (768 MB at `MaxRAMPercentage=75`).
3. **AOT class linking is off** (`-XX:-AOTClassLinking`). With it, Temurin 26.0.2's cache of this
   application failed every start with `InternalError … loading aot-linked classes`, even with
   an identical command line and no container limits. With it off, the cache keeps the
   loaded and parsed classes (JEP 514) and loads cleanly. The training log also shows Spring's
   `ClassFileMetadataReader` family "cannot be archived" (defined by a Spring class loader),
   which is expected and harmless.

## Results

**Local, 2026-12-01** (`docker run --cpus=0.5 --memory=1g`, amd64 host, three starts each):

| Image | Spring context | JVM running for |
|---|---|---|
| production `Dockerfile` | 9.7 / 10.0 / 10.8 s | 10.5 / 10.9 / 11.8 s |
| `Dockerfile.aot` (no class linking) | 6.5 / 6.7 / 7.3 s | 7.1 / 7.2 / 7.9 s |

About **a third faster** (median 10.0 s to 6.7 s), for an 85 MB larger image.

**On Fargate, 0.5 vCPU / 1 GB, arm64, production image only** (the proof session, 2026-12-02,
`infra/scripts/startup-times.sh`):

| Service | Spring context, per task | JVM running for |
|---|---|---|
| seat-inventory | 10.7 / 13.2 / 14.4 / 20.6 s | 11.7 / 14.3 / 15.4 / 22.5 s |
| checkout | 22.4 / 22.6 / 25.2 / 37.3 s | 23.5 / 23.8 / 26.6 / 39.4 s |

Graviton at 0.5 vCPU is slower than the laptop's half core, so a third off is worth more there.

**The AOT image on Fargate was not measured.** The cache has to be trained on the architecture it
runs on, and the owner's laptop is amd64 with no arm64 emulation registered. A cache trained
under QEMU could also be refused on Graviton (it records the CPU's features), which would measure
the emulator rather than the cache. The route is a native build on `images.yml`'s arm64 runner.

## Decision

**Deferred to Phase 3 (2026-12-02).** The local third and the slow Fargate baseline both argue
for it, but D7 adopts it only on a Fargate measurement. In Phase 3, build `Dockerfile.aot` on
the arm64 runner, run seat-inventory on it for one session, and compare with the table above. If
the third holds, adopt it for the five services (the same three flags) and measure the Lambdas'
INIT the same way (retro §9). Until then `images.yml` builds the production `Dockerfile` only.
