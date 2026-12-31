# Zero-Dependency Named SQL Parameters (Raw JDBC)

Load this reference when writing raw JDBC queries without Spring JDBC or JDBI.

Standard JDBC only supports positional `?` placeholders, which are brittle to reorder, while string interpolation (`String.format`) introduces SQL injection risks. Wrap `PreparedStatement` in a lightweight `AutoCloseable` `NamedStatement` helper (see `examples/NamedStatement.java` for the standalone file):
- **Parse on init:** Scan the SQL string once to replace `:paramName` tokens with `?` while skipping single-quoted literals and PostgreSQL `::` casts, storing `Map<String, List<Integer>>` of parameter names to 1-based JDBC indices.
- **Fail fast:** Validate `Connection` and `sql` with `Objects.requireNonNull` in the constructor, and throw `IllegalArgumentException` if a caller binds an unknown parameter name.
- **Bind by name:** Expose typed setters (`setString`, `setInt`, `setLong`, `setObject`) that iterate over all mapped indices for a name so repeated parameters bind consistently.
- **Delegate lifecycle:** Forward `executeQuery()`, `executeUpdate()`, and `close()` to the underlying `PreparedStatement` for `try-with-resources`.

## Usage Example

```java
String sql = "SELECT id, title FROM events "
    + "WHERE owner_id = :ownerId "
    + "  AND starts_at >= :windowStart "
    + "  AND starts_at < :windowEnd "
    + "  AND status != 'cancelled'";

try (NamedStatement stmt = new NamedStatement(connection, sql)) {
  stmt.setString("ownerId", ownerId)
      .setLong("windowStart", startMs)
      .setLong("windowEnd", endMs);

  try (ResultSet rows = stmt.executeQuery()) {
    // Map ResultSet rows into immutable domain objects at the shell boundary.
  }
}
```
