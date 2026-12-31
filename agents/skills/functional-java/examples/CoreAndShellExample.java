package com.example.clock;

import java.io.UnsupportedEncodingException;
import java.net.URLDecoder;
import java.util.Objects;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Complete Functional Core + Imperative Shell reference (Java 8 / Android API 23 safe).
 */
public final class CoreAndShellExample {
  private CoreAndShellExample() {}

  // =========================================================================
  // 1. FUNCTIONAL CORE — Pure types, parsers, and policies (Plain-JVM testable)
  // =========================================================================

  public enum ClockCategory {
    HEALTHY,
    IMPLAUSIBLE_DATE,
    CLOCK_MISMATCH,
    TIMEZONE_MISMATCH
  }

  public enum RecoveryReason {
    NOT_NEEDED,
    OFFLINE,
    PERMISSION_MISSING,
    AUTOMATIC_TIME_DISABLED,
    RATE_LIMITED,
    REQUEST_NOW
  }

  public static final class ClockSnapshot {
    public final long deviceEpochMs;
    public final long elapsedRealtimeMs;
    public final String deviceTimeZoneId;
    public final boolean wifiConnected;
    public final boolean automaticTimeEnabled;
    public final boolean secureSettingsGranted;

    public ClockSnapshot(
        long deviceEpochMs,
        long elapsedRealtimeMs,
        String deviceTimeZoneId,
        boolean wifiConnected,
        boolean automaticTimeEnabled,
        boolean secureSettingsGranted) {
      this.deviceEpochMs = deviceEpochMs;
      this.elapsedRealtimeMs = elapsedRealtimeMs;
      this.deviceTimeZoneId = deviceTimeZoneId;
      this.wifiConnected = wifiConnected;
      this.automaticTimeEnabled = automaticTimeEnabled;
      this.secureSettingsGranted = secureSettingsGranted;
    }
  }

  public static final class TrustedTimeSample {
    public final boolean available;
    public final long epochMs;
    public final String timeZoneId;
    public final String diagnostic;

    private TrustedTimeSample(boolean available, long epochMs, String timeZoneId, String diagnostic) {
      this.available = available;
      this.epochMs = epochMs;
      this.timeZoneId = timeZoneId;
      this.diagnostic = diagnostic;
    }

    public static TrustedTimeSample available(long epochMs, String timeZoneId) {
      return new TrustedTimeSample(true, epochMs, timeZoneId, null);
    }

    public static TrustedTimeSample unavailable(String diagnostic) {
      return new TrustedTimeSample(false, 0L, null, diagnostic);
    }
  }

  public static final class RecoveryPlan {
    public final ClockCategory category;
    public final RecoveryReason reason;
    public final boolean shouldNudgeNetworkTime;
    public final long nextLastRetryMs;

    public RecoveryPlan(
        ClockCategory category,
        RecoveryReason reason,
        boolean shouldNudgeNetworkTime,
        long nextLastRetryMs) {
      this.category = category;
      this.reason = reason;
      this.shouldNudgeNetworkTime = shouldNudgeNetworkTime;
      this.nextLastRetryMs = nextLastRetryMs;
    }
  }

  public static final class DecodeResult {
    public final String value;
    public final String error;

    private DecodeResult(String value, String error) {
      this.value = value;
      this.error = error;
    }

    public static DecodeResult ok(String value) { return new DecodeResult(value, null); }
    public static DecodeResult err(String error) { return new DecodeResult(null, error); }

    public boolean isOk() { return error == null; }
  }

  public static final class ClockPolicy {
    static final long MIN_PLAUSIBLE_MS = 1_577_836_800_000L; // 2020-01-01T00:00:00Z
    static final long MAX_PLAUSIBLE_MS = 4_102_444_800_000L; // 2100-01-01T00:00:00Z
    static final long MAX_DRIFT_MS = 121_000L;
    static final long RETRY_COOLDOWN_MS = 60_000L;

    private ClockPolicy() {}

    /** Pure parser returning a typed outcome instead of null on malformed input. */
    public static DecodeResult decodeQueryComponent(String raw) {
      if (raw == null) return DecodeResult.err("missing_query_value");

      try {
        return DecodeResult.ok(URLDecoder.decode(raw, "UTF-8"));
      } catch (IllegalArgumentException | UnsupportedEncodingException invalid) {
        return DecodeResult.err("invalid_percent_encoding");
      }
    }

    /** Pure query: classifies clock health from explicit inputs with zero side effects. */
    public static ClockCategory diagnoseClock(ClockSnapshot snapshot, TrustedTimeSample sample) {
      if (snapshot.deviceEpochMs < MIN_PLAUSIBLE_MS || snapshot.deviceEpochMs > MAX_PLAUSIBLE_MS) {
        return ClockCategory.IMPLAUSIBLE_DATE;
      }

      if (!sample.available) return ClockCategory.HEALTHY;

      long driftMs = Math.abs(snapshot.deviceEpochMs - sample.epochMs);
      if (driftMs > MAX_DRIFT_MS) return ClockCategory.CLOCK_MISMATCH;

      if (sample.timeZoneId != null
          && !sample.timeZoneId.isEmpty()
          && snapshot.deviceTimeZoneId != null
          && !sample.timeZoneId.equals(snapshot.deviceTimeZoneId)) {
        return ClockCategory.TIMEZONE_MISMATCH;
      }

      return ClockCategory.HEALTHY;
    }

    /** Command-Query Separation: computes the next state + side-effect plan without executing it. */
    public static RecoveryPlan planClockRecovery(
        ClockSnapshot snapshot,
        TrustedTimeSample sample,
        boolean startupCheck,
        long lastRetryMs) {
      ClockCategory category = diagnoseClock(snapshot, sample);
      boolean recoveryNeeded = startupCheck || category != ClockCategory.HEALTHY;

      if (!recoveryNeeded) {
        return new RecoveryPlan(category, RecoveryReason.NOT_NEEDED, false, lastRetryMs);
      }

      if (!snapshot.wifiConnected) {
        return new RecoveryPlan(category, RecoveryReason.OFFLINE, false, lastRetryMs);
      }

      if (!snapshot.secureSettingsGranted) {
        return new RecoveryPlan(category, RecoveryReason.PERMISSION_MISSING, false, lastRetryMs);
      }

      if (!snapshot.automaticTimeEnabled) {
        return new RecoveryPlan(category, RecoveryReason.AUTOMATIC_TIME_DISABLED, false, lastRetryMs);
      }

      if (snapshot.elapsedRealtimeMs - lastRetryMs < RETRY_COOLDOWN_MS) {
        return new RecoveryPlan(category, RecoveryReason.RATE_LIMITED, false, lastRetryMs);
      }

      return new RecoveryPlan(
          category,
          RecoveryReason.REQUEST_NOW,
          true,
          snapshot.elapsedRealtimeMs);
    }
  }

  // =========================================================================
  // 2. IMPERATIVE SHELL — Thin boundary owning I/O, lifecycle, and execution
  // =========================================================================

  public interface ClockEnvironment {
    ClockSnapshot readSnapshot();
    TrustedTimeSample fetchTrustedTime();
    boolean requestAutomaticTimeSync();
    void logWarning(String message, Throwable cause);
  }

  public static final class ClockMonitorShell implements AutoCloseable {
    private final ClockEnvironment env;
    private final ScheduledExecutorService scheduler;
    private final AtomicBoolean started = new AtomicBoolean(false);
    private final Runnable pollTask;

    private ScheduledFuture<?> scheduledPoll;
    private long lastRetryMs = -ClockPolicy.RETRY_COOLDOWN_MS;
    private volatile RecoveryPlan latestPlan;

    /** Side-effect-free, fail-fast constructor: validates dependencies and assigns fields only. */
    public ClockMonitorShell(ClockEnvironment env) {
      this.env = Objects.requireNonNull(env, "env");
      this.scheduler = Executors.newSingleThreadScheduledExecutor();
      this.pollTask = new Runnable() {
        @Override
        public void run() {
          runClockCheck(false);
        }
      };
    }

    /** Guarded against accidental double-start via AtomicBoolean. */
    public void start() {
      if (!started.compareAndSet(false, true)) return;

      scheduler.execute(new Runnable() {
        @Override
        public void run() {
          runClockCheck(true);
        }
      });

      scheduledPoll = scheduler.scheduleAtFixedRate(pollTask, 5, 5, TimeUnit.MINUTES);
    }

    public RecoveryPlan latestPlan() {
      return latestPlan;
    }

    private void runClockCheck(boolean startupCheck) {
      try {
        ClockSnapshot snapshot = env.readSnapshot();
        TrustedTimeSample sample = env.fetchTrustedTime();
        RecoveryPlan plan = ClockPolicy.planClockRecovery(snapshot, sample, startupCheck, lastRetryMs);

        lastRetryMs = plan.nextLastRetryMs;
        latestPlan = plan;

        if (plan.shouldNudgeNetworkTime) {
          env.requestAutomaticTimeSync();
        }
      } catch (RuntimeException failure) {
        env.logWarning("Clock check failed unexpectedly", failure);
      }
    }

    @Override
    public void close() {
      if (scheduledPoll != null) scheduledPoll.cancel(false);
      scheduler.shutdownNow();
    }
  }
}
