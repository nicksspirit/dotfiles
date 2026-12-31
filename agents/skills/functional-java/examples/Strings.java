package com.example.core;

import java.util.List;

/**
 * Pure string helpers for Java 8 / Android API 23 runtimes without L8 core desugaring.
 */
public final class Strings {
  private Strings() {}

  public static String join(String delimiter, List<String> parts) {
    if (parts == null || parts.isEmpty()) return "";

    String sep = delimiter == null ? "" : delimiter;
    StringBuilder joined = new StringBuilder();

    for (int i = 0; i < parts.size(); i++) {
      if (i > 0) joined.append(sep);
      joined.append(parts.get(i));
    }

    return joined.toString();
  }

  public static boolean isBlank(String value) {
    return value == null || value.trim().isEmpty();
  }

  public static String trimToEmpty(String value) {
    return value == null ? "" : value.trim();
  }
}
