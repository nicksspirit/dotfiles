# Android API 23 & Java 8 Core Reference

Load this reference when building with `-source 8 -target 8` or targeting Android `minSdk < 26` without L8 core library desugaring (`desugar_jdk_libs`).

## Stdlib API Trap (Raw `javac` + `d8` Against Newer Platform SDKs)

Compiling against a newer Android platform (e.g., API 34) with `--min-sdk-version 23` allows post-API-23 standard library calls to compile cleanly and run on newer test devices (e.g., API 27), then crash at runtime with `NoClassDefFoundError` or `NoSuchMethodError` on Android 6.0 (API 23).

| Unavailable on API 23 (Crash Risk) | Added In | Safe API 23 Replacement |
| :--- | :--- | :--- |
| `java.util.Optional` | API 24 | Shared zero-dependency `Result<T, E>` or explicit domain outcome class |
| `java.util.function.*` | API 24 | Custom `@FunctionalInterface` or plain typed callbacks |
| `java.util.stream.*` | API 24 | Plain `for` loops or small shared pure collection helpers returning unmodifiable lists |
| `java.time.*` | API 26 | Epoch `long` millis + explicit `TimeZone` parameter (centralized in shared date helpers when repeated) |
| `String.join(...)` | API 26 | Shared pure polyfill (`Strings.join(delimiter, parts)`) |
| `List.of()` / `Map.of()` / `Set.of()` | API 30 | Shared pure polyfills (`Lists.of(...)`, `Maps.of(...)`, `Sets.of(...)`) wrapping `Collections.unmodifiable*` |

## Safe Java 8 Functional Core Primitives

### Simple Immutable Data Object (Java 8 `record` Equivalent)

Use `final class` with `public final` fields and a single constructor; skip redundant getters on internal core types.

```java
public final class OfflineViewModel {
  public final String title;
  public final String body;
  public final boolean showSignIn;

  public OfflineViewModel(String title, String body, boolean showSignIn) {
    this.title = title;
    this.body = body;
    this.showSignIn = showSignIn;
  }
}
```

### Zero-Dependency `Result<T, E>`

See `examples/Result.java` for the standalone copy-pasteable file.

```java
public final class Result<T, E> {
  public final T value;
  public final E error;

  private Result(T value, E error) {
    this.value = value;
    this.error = error;
  }

  public static <T, E> Result<T, E> ok(T value) { return new Result<>(value, null); }
  public static <T, E> Result<T, E> err(E error) { return new Result<>(null, error); }

  public boolean isOk() { return error == null; }
}
```

### Shared Polyfill Utilities for Missing Stdlib Capabilities

Do not sacrifice call-site readability to Java 8 / API 23 limits by scattering verbose `StringBuilder` loops or `Collections.unmodifiableList(Arrays.asList(...))` calls across the codebase. Whenever a modern stdlib helper is unavailable at the target `-source` or `minSdk` level, write one tiny, zero-dependency pure utility method matching the ergonomics of the modern API and reuse it everywhere (adding only the helpers the project actually uses).

See `examples/Strings.java` and `examples/Lists.java` for drop-in implementations. The exact same pattern applies to `Maps.of(...)`, `Sets.of(...)`, bounded stream readers, or simple collection transforms whenever a codebase needs them repeatedly.

### Closed State + Explicit Plan (Core -> Shell Boundary)

The core returns an immutable plan; the shell switches on `plan.action` to read from cache, fetch over the network, or show an offline state.

```java
public final class SyncPolicy {
  public enum Action { USE_CACHE, FETCH_REMOTE, REPORT_OFFLINE }

  public static final class SyncPlan {
    public final Action action;
    public final long nextCheckAtMs;

    public SyncPlan(Action action, long nextCheckAtMs) {
      this.action = action;
      this.nextCheckAtMs = nextCheckAtMs;
    }
  }

  private SyncPolicy() {}

  public static SyncPlan planSync(
      boolean online,
      boolean hasFreshCache,
      long nowMs,
      long refreshIntervalMs) {
    if (hasFreshCache) {
      return new SyncPlan(Action.USE_CACHE, nowMs + refreshIntervalMs);
    }

    if (!online) {
      return new SyncPlan(Action.REPORT_OFFLINE, nowMs);
    }

    return new SyncPlan(Action.FETCH_REMOTE, nowMs + refreshIntervalMs);
  }
}
```

### Java 8 Lambdas & `@FunctionalInterface`

Safely desugared by `d8` to API 23. Use for shell wiring, storing any callback that must be unregistered or canceled in a field rather than re-creating a method reference (`this::timeout`).
