package com.example.core;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

/**
 * Pure immutable list helpers for Java 8 / Android API 23 runtimes.
 */
public final class Lists {
  private Lists() {}

  @SafeVarargs
  public static <T> List<T> of(T... items) {
    if (items == null || items.length == 0) return Collections.emptyList();

    return Collections.unmodifiableList(new ArrayList<>(Arrays.asList(items)));
  }

  public static <T> List<T> copyOf(List<T> source) {
    if (source == null || source.isEmpty()) return Collections.emptyList();

    return Collections.unmodifiableList(new ArrayList<>(source));
  }
}
