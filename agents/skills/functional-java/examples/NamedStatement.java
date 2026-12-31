package com.example.db;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Lightweight zero-dependency wrapper enabling :paramName bindings on raw JDBC PreparedStatement.
 */
public final class NamedStatement implements AutoCloseable {
  private final PreparedStatement statement;
  private final Map<String, List<Integer>> indices = new HashMap<>();

  public NamedStatement(Connection connection, String sql) throws SQLException {
    Objects.requireNonNull(connection, "connection");
    Objects.requireNonNull(sql, "sql");

    String parsedSql = parseNamedParameters(sql, indices);
    this.statement = connection.prepareStatement(parsedSql);
  }

  private static String parseNamedParameters(String sql, Map<String, List<Integer>> indexMap) {
    StringBuilder parsed = new StringBuilder(sql.length());
    boolean inSingleQuote = false;
    int paramIndex = 1;

    for (int i = 0; i < sql.length(); i++) {
      char c = sql.charAt(i);
      if (c == '\'') {
        inSingleQuote = !inSingleQuote;
        parsed.append(c);
        continue;
      }

      if (!inSingleQuote && c == ':' && i + 1 < sql.length()) {
        if (sql.charAt(i + 1) == ':') {
          parsed.append("::");
          i++;
          continue;
        }

        if (Character.isJavaIdentifierStart(sql.charAt(i + 1))) {
          int end = i + 2;
          while (end < sql.length() && Character.isJavaIdentifierPart(sql.charAt(end))) end++;

          String name = sql.substring(i + 1, end);
          List<Integer> positions = indexMap.get(name);
          if (positions == null) {
            positions = new ArrayList<>();
            indexMap.put(name, positions);
          }

          positions.add(paramIndex++);
          parsed.append('?');
          i = end - 1;
          continue;
        }
      }

      parsed.append(c);
    }

    return parsed.toString();
  }

  public NamedStatement setString(String name, String value) throws SQLException {
    for (int idx : indexesFor(name)) statement.setString(idx, value);
    return this;
  }

  public NamedStatement setInt(String name, int value) throws SQLException {
    for (int idx : indexesFor(name)) statement.setInt(idx, value);
    return this;
  }

  public NamedStatement setLong(String name, long value) throws SQLException {
    for (int idx : indexesFor(name)) statement.setLong(idx, value);
    return this;
  }

  public NamedStatement setObject(String name, Object value) throws SQLException {
    for (int idx : indexesFor(name)) statement.setObject(idx, value);
    return this;
  }

  private List<Integer> indexesFor(String name) {
    List<Integer> list = indices.get(name);
    if (list == null) throw new IllegalArgumentException("Unknown SQL parameter: " + name);
    return list;
  }

  public ResultSet executeQuery() throws SQLException {
    return statement.executeQuery();
  }

  public int executeUpdate() throws SQLException {
    return statement.executeUpdate();
  }

  @Override
  public void close() throws SQLException {
    statement.close();
  }
}
