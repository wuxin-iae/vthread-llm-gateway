# vthread-llm-gateway Repository Constitution (`AGENTS.md`)

`vthread-llm-gateway` is a clean-room, open-source, multi-protocol LLM gateway (OpenAI HTTP/SSE + WSS, Anthropic HTTP/SSE, Google Gemini HTTP/SSE) built on **JDK 21 Virtual Threads** and **Spring Boot 3.4.x**, paired with a controllable-latency mock LLM cluster (`vthread-mock-llm`) and reproducible JVM benchmark harness (`vthread-bench`).

## Locked Architecture

- **Web & Streaming**: Spring Boot 3.4.x + Spring MVC (`spring.threads.virtual.enabled=true`) + `StreamingResponseBody` single-virtual-thread direct write (no `SseEmitter`).
- **HTTP/SSE Transport**: Apache HttpClient 5.4+ with custom `HttpClientConnectionManager` SPI (`VtgHttpConnectionManager`).
- **WebSocket Transport**: JDK 21 native `java.net.http.WebSocket` with custom `VtgWsConnectionPool`.
- **Governance & Cache**: Redis Lua two-phase RPM/TPM accounting with Fail-Open (`>50ms`), Caffeine L1 exact `SHA-256 + dual-track version` cache.
- **Modules** (`groupId`: `dev.vthread.gateway`):
  - `vthread-common`: Canonical IR, errors, headers (`X-Vtg-*`), protocol adapter SPI, token estimator.
  - `vthread-mock-llm`: Controllable-latency mock upstream for OpenAI/Anthropic/Gemini/WSS + internal admin port `8091`.
  - `vthread-gateway`: Multi-protocol gateway, white-box pools, bulkhead, circuit breaker, Redis Lua limiter, L1 cache, Actuator/Prometheus (`8081`).
  - `vthread-bench`: Reproducible load generator and experiment harness.

## 6 Non-Negotiable Engineering Redlines

1. **Zero Virtual Thread Pinning**:
   - Strictly forbid `synchronized` on all I/O, connection pool, cache refresh, circuit-breaker, and rate-limit paths.
   - Use `ReentrantLock`, `ConcurrentHashMap`, `Atomic*`, or `Semaphore` instead (only an explicit, default-off `AntiPattern` toggle for Experiment 2 contrast is permitted).
   - Experiment 2 main path must verify JFR `jdk.VirtualThreadPinned = 0`.
2. **Option C White-Box Transport & Safe Retry**:
   - HTTP/SSE must use Apache HttpClient 5.4+ custom `HttpClientConnectionManager` SPI (`VtgHttpConnectionManager`).
   - Evictor scans **only** `IDLE` entries using `lastReleasedTime`.
   - `lease()` enforces the Safety Margin; Leak Detection tracks `acquireTime` with checkout stack traces independently.
   - Safe retry truth table: allow at most **1 retry** only when `reusedFromPool == true`, response headers have not been received, request body is replayable, and the failure is `NoHttpResponseException`, `EOFException`, or `SocketException` (connection reset). Zero retries on `SocketTimeoutException`, new-connection failures, or post-header/mid-stream errors.
   - WebSocket uses JDK 21 native `java.net.http.WebSocket` + `VtgWsConnectionPool` (`IDLE`/`ACTIVE`/`DRAINING`/`CLOSED`, `±20%` jittered `max-lifetime`).
3. **Direct Streaming & Cancel Propagation**:
   - Use `StreamingResponseBody` on a single virtual thread (avoid cross-thread `SseEmitter` dispatch).
   - Emit periodic `: ping\n\n` keep-alive frames and flush during TTFT wait.
   - On client disconnect or timeout, immediately invoke `ManagedHttpClientConnection.close(CloseMode.IMMEDIATE)` and verify cancellation via mock `cancelledStreams`.
4. **AI Governance, Rate Limiting & Exact Cache**:
   - Redis Lua accounting uses `vtg:rl:resv:{reqId}` (TTL `120s`) for cross-minute idempotent reserve/reconcile.
   - Redis errors or timeouts (`>50ms`) must **Fail-Open** with metrics; never take down the primary inference path.
   - Cross-protocol fallback triggers **only before the first content chunk** is written; errors are re-encoded into the caller's native protocol JSON with `X-Vtg-*` diagnostic headers.
   - L1 cache applies only to single-turn requests with `cacheSwitch=true`, using exact `SHA-256 + dual-track version` (no fuzzy semantic/vector matching).
5. **Strict TDD & Verification Before Completion**:
   - For core logic (protocol adapters, pool state machine, safe retry, Redis Lua limiter, circuit breaker, L1 cache hasher), write a failing test first, implement minimal code, and run fresh `./mvnw -B verify` (or `./mvnw -B test`).
   - Never weaken assertions, mock away core behavior under test, or claim completion without fresh command output and exit code `0`.
6. **Container Security, Isolation & Clean-Room Hygiene**:
   - Keep business port `8080` and management port `8081` physically isolated. Never expose `8081`, `6379`, `9090`, `3000`, or `8091` publicly.
   - Gateway JVM must set `-Dsun.net.inetaddr.ttl=5` for dynamic service discovery.
   - CD uses immutable tags (`sha-<short>`) plus `.last_good_tag` rollback.
   - Never commit secrets, `.env` files, personal paths, or local `.sdd/` artifacts.

## Build & Verification Commands

```bash
# Unit tests across all 4 modules
./mvnw -B test

# Full build + unit tests + Failsafe integration tests (*IT)
./mvnw -B verify
```

(On Windows PowerShell use `.\mvnw.cmd -B test` / `.\mvnw.cmd -B verify`.)

## OpenSpec SDD Workflow

- Feature specs, designs, and atomic task cards live under `openspec/changes/<change-id>/`.
- Stay strictly within the `Allowed Files / Scope` declared by the assigned `Task-XX` card.
- If a spec gap or contradiction is found, stop editing and record `SPEC_ISSUE` in `openspec/changes/<change-id>/handoffs/task-XX-report.md`.
- Always write structured delivery receipts to `handoffs/task-XX-report.md` and address findings from `reviews/task-XX-adversarial.md` with regression tests.

## Git Branch & Worktree Workflow

- Protected branches: `main` (production baseline; pushing to it triggers CD) and `develop` (integration baseline). Never push directly to either, and never force-push or delete them.
- Every development branch is cut from the latest `origin/develop` and merged back via pull request. `main` only receives release PRs from `develop` or hotfix PRs from `hotfix/*`; hotfixes must be back-merged into `develop`. Only promote `develop` after its CI and the documented release gates pass.
- One worktree per branch/task; keep worktrees outside the repository (default sibling `<repo>-wt`). Never check out one branch in two worktrees, and never implement features in the `main` worktree.
- Follow [docs/GIT_WORKFLOW.md](docs/GIT_WORKFLOW.md) for the complete workflow, release evidence, and parallel-worktree isolation rules (ports, Compose, `.env`, `target/`).
