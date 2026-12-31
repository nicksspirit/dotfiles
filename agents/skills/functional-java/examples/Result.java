package com.example.core;

import java.util.Objects;

/**
 * Zero-dependency typed result for fallible pure functions (parsers, decoders, validators).
 * Safe on Java 8 and Android API 23 without L8 core library desugaring.
 */
public final class Result<T, E> {
  public final T value;
  public final E error;

  private Result(T value, E error) {
    this.value = value;
    this.error = error;
  }

  public static <T, E> Result<T, E> ok(T value) {
    return new Result<>(value, null);
  }

  public static <T, E> Result<T, E> err(E error) {
    return new Result<>(null, Objects.requireNonNull(error, "error"));
  }

  public boolean isOk() {
    return error == null;
  }

  public boolean isErr() {
    return error != null;
  }

  public T valueOr(T fallback) {
    return isOk() ? value : fallback;
  }
}
