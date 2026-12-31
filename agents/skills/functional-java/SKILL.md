---
name: functional-java
description: Functional Core, Imperative Shell for native Java and Android. Use when writing, refactoring, or reviewing Java code.
---

# Functional Java

Apply **Functional Core, Imperative Shell** using native Java features and zero third-party dependencies.

## 1. Inspect the Build Target First

Read the repository's build configuration (`build.sh`, `build.gradle`, `pom.xml`, `Makefile`) before writing code to confirm:
- Java `-source` / `-target` level
- Android `minSdk`, compile SDK, and whether L8 core library desugaring (`desugar_jdk_libs`) is enabled

**Branch pointers:**
- When targeting `-source 8` or Android `minSdk < 26` without L8 desugaring, read `references/android-api23.md` before writing any code.
- When targeting Java 17+ on Android with `d8` (no L8), use `record`, `sealed interface`, `switch` expressions, and `instanceof` patterns, and read `references/android-api23.md` for the Android stdlib compatibility table.
- When targeting Java 21+ on standard JVM, use `record`, `sealed interface`, exhaustive `switch` pattern matching, `Optional`, `java.time`, and `List.of`.
- When using raw JDBC without Spring JDBC or JDBI, read `references/jdbc-named-params.md`.
- See `examples/` for copy-pasteable reference implementations (`Result.java`, `Strings.java`, `Lists.java`, `CoreAndShellExample.java`, `NamedStatement.java`).

## 2. Functional Core Rules

Keep all decisions, parsing, state transitions, view-model derivation, and reconciliation plans inside a **pure core**:
- **Explicit inputs:** Pass timestamps (`long nowMs`), `TimeZone`, and configuration as parameters. Keep `System.currentTimeMillis()`, `SystemClock`, and `TimeZone.getDefault()` in the shell.
- **Simple native data objects & typed outcomes:** Represent closed states with `enum` and structured payloads with simple native immutable data objects (`record` on Java 17+, compact `final class` with `public final` fields on Java 8/11). Return `Result<T, E>` or a typed domain outcome from every fallible pure function—including parsers, decoders, and validators—rather than returning `null`. Replace groups of related mutable booleans with one explicit state type.
- **Serialize at the edge:** Keep `JSONObject`, `JSONArray`, `Cursor`, and raw HTTP query strings strictly at the shell boundary. Core functions accept and return typed domain models.
- **Command-Query Separation:** Pure queries compute and return values; decisions that trigger side effects return an explicit immutable `Plan` or `Transition` (next state + actions) for the shell to execute.
- **Domain verbs:** Name pure functions after the domain behavior (`evaluateTwoFingerHold`, `classifyPortalResponse`, `deriveOfflineOverlay`, `reconcileNavigationService`). Reserve generic names (`reduce`, `fold`, `step`, `handle`) for nothing—always pick the concrete domain verb.
- **Compact modeling:** Prefer a flat immutable value object plus an `enum` over multi-class inheritance trees when both make invalid states unrepresentable.
- **Shared pure utilities & stdlib polyfills:** Whenever a clean standard-library capability is missing from the target Java/Android runtime (`String.join`, `List.of`, `Map.of`, collection transforms) or a pure helper is needed across modules (MIME lookup, bounded stream reading, URL redaction), centralize it once in a small, zero-dependency pure utility class (`Strings`, `Lists`, `Streams`, `Urls`) rather than repeating verbose boilerplate inline. Only add helpers the codebase actually uses.
- **Fail-closed & safe logging:** Reject invalid inputs (schemes, certificates, date ranges, IDs) explicitly at the boundary. Redact credentials, user info, query strings, and fragments in a pure helper before logging.
- **Top-to-bottom flow:** Order code along execution order: Entry & Parsing -> Core Policies & Transitions -> View Models -> Shell Wiring.
- **Visual paragraphing:** Separate distinct logical blocks (guard clauses, input setup, loops, state transitions, and return blocks) with a single blank line across both core and shell code, especially inside longer method bodies where extracting a helper would add noise.

## 3. Imperative Shell Rules

Keep `Activity`, `Service`, `BroadcastReceiver`, repositories, and HTTP handlers as a **thin shell** that translates I/O into core inputs and executes returned plans:
- **Side-effect-free, fail-fast constructors:** Validate injected dependencies with `Objects.requireNonNull(dep, "dep")` and assign fields only. Start background threads, bind sockets, and open files/databases in explicit `start()` or factory methods so every class is constructible in tests and fails fast on missing wiring.
- **Structured, guarded lifecycles:** Implement `AutoCloseable` on every component owning an `ExecutorService`, `ServerSocket`, `SQLiteOpenHelper`, or `BroadcastReceiver`. Guard `start()` with `private final AtomicBoolean started = new AtomicBoolean(false)` (`compareAndSet(false, true)`) so repeated calls are safely idempotent or throw `IllegalStateException`. Use bounded executors and explicit shutdown; replace raw spin-wait `Thread.sleep` loops with bounded waits or scheduled tasks.
- **Decode once at the ingress edge:** URL-decode query parameters once when parsing an HTTP request so downstream repositories receive plain strings.
- **Stable callback identity:** Store a concrete `Runnable` field whenever scheduling and canceling `Handler` callbacks (each `this::method` evaluation allocates a distinct `Runnable` and silently misses `removeCallbacks`).
- **One repository pattern per codebase:** Standardize persistence (pick SQLite **or** `AtomicFile` per domain rather than splitting one entity across SQLite and `SharedPreferences`), concurrency model, and error channel across repositories.
- **Explicit error propagation:** Log the failing identifier and root cause at the shell boundary and surface a typed failure state; remove empty catch blocks.
- **Clean module seams:** Move cross-cutting pure helpers into dedicated shared utility classes rather than reaching across unrelated components or coordinating via mutable static fields.
- **Schema discipline:** Keep `CREATE TABLE` and seed statements in `SQLiteOpenHelper.onCreate` / `onUpgrade`, leaving `onOpen` side-effect-free.
- **Use the available JSON serializer:** Build JSON with `org.json.JSONObject` at the HTTP/storage edge rather than hand-rolling string escapers.

## 4. Completion Criteria

Work is complete only when every condition holds:
1. **Toolchain verified:** Every new or edited symbol is legal at the repository's `-source` level and `minSdk` runtime (including stdlib method availability without L8 desugaring), with zero added third-party dependencies.
2. **Core purity proven:** Every new or refactored core class has zero Android/OS/IO/clock/ambient-timezone imports, returns typed `Result<T, E>` or domain outcomes instead of `null` on failure, and is covered by plain-JVM unit tests without mocks or emulators.
3. **Boundaries audited:** Every touched constructor validates injected dependencies with `Objects.requireNonNull` and stays side-effect-free; every touched `start()` method is guarded against double-start with `AtomicBoolean`; every touched resource owner implements `AutoCloseable`; every touched `catch` logs or propagates a typed error; every touched `Handler` cancellation uses a stored `Runnable` reference; every touched JSON/SQL/query boundary parses into typed domain objects at the edge.
4. **Naming, layout & compactness checked:** Every new or refactored core function uses a concrete domain verb, no related boolean flags remain where an `enum` or immutable state object fits, repeated missing-stdlib workarounds are centralized in shared pure utilities, and distinct logical blocks inside method bodies are separated by blank lines.
