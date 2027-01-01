# vthread-llm-gateway

> JDK 21 Virtual-Thread Multi-Protocol LLM Gateway with White-Box Connection Pooling, Redis Lua Governance & Reproducible JVM Benchmarks.

Go and Rust proved what an LLM gateway can do for long-lived streaming traffic. **`vthread-llm-gateway`** explores—and verifies with reproducible Linux benchmarks—how modern **JDK 21 (Virtual Threads + Generational ZGC + Pinning-Free White-Box Pooling)** solves Java's classic thread, carrier-pinning, and tail-latency pitfalls under slow SSE/WSS inference workloads.

## Modules

| Module | Description |
| --- | --- |
| `vthread-common` | Canonical IR, error model, `X-Vtg-*` diagnostic headers, protocol adapter SPI, token estimator |
| `vthread-mock-llm` | Controllable-latency mock upstream for OpenAI / Anthropic / Gemini / WebSocket + internal admin API (`8091`) |
| `vthread-gateway` | Multi-protocol gateway (`8080`), isolated Actuator/Prometheus (`8081`), Option C pools, Redis Lua limiter, L1 cache |
| `vthread-bench` | Reproducible benchmark client & experiment harness |

## Quickstart

Prerequisites: **JDK 21+** (Maven Wrapper `3.9.9` included).

```bash
# Run unit tests
./mvnw -B test

# Run full build + unit tests + integration tests (*IT)
./mvnw -B verify
```

On Windows PowerShell:

```powershell
.\mvnw.cmd -B verify
```

## Architecture & Engineering Guardrails

See [AGENTS.md](AGENTS.md) for the locked architecture and the 6 non-negotiable engineering redlines enforced across every module (zero `synchronized` pinning, white-box `VtgHttpConnectionManager` SPI + `VtgWsConnectionPool`, `StreamingResponseBody` direct write, Fail-Open Redis Lua accounting, TDD, and port isolation).

## Branching & Multi-Worktree Workflow

All development branches are cut from `origin/develop` and merged into `main` only after `develop` passes the release gates. Parallel development uses one Git worktree per branch/task, kept outside the repository. See [docs/GIT_WORKFLOW.md](docs/GIT_WORKFLOW.md) for the convention, CI gates, and the `scripts/worktree.ps1` helper.

## Deployment & Operations

See [docs/OPERATIONS.md](docs/OPERATIONS.md) for the production deployment history, CI/CD and ACR workflow explanation, rollback procedure, and day-to-day maintenance runbook.

## Roadmap

- [x] **M0 (Part 1)**: Repository scaffold, `AGENTS.md` constitution, 4-module Maven skeleton (JDK 21 / Spring Boot 3.4.5), GitHub Actions CI
- [x] **M0 (Part 2)**: Multi-stage Dockerfiles, `compose.yaml` (Redis / Prometheus / Grafana), `.env.example`, immutable-tag CD rollback & base-image sync workflows
- [ ] **M1**: `vthread-common` Canonical IR & 3-protocol adapters + `vthread-mock-llm`
- [ ] **M2**: Gateway streaming core, bulkhead, circuit breaker, Redis Lua limiter & Experiment 2
- [ ] **M3**: Option C white-box HTTP/SSE & WebSocket connection pools & Experiment 3
- [ ] **M4**: Dual-track `version` L1 exact cache, Experiments 1 & 4, Grafana dashboards & bilingual docs

## License

Licensed under the [Apache License 2.0](LICENSE).
