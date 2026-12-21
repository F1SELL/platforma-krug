package ru.itmo.krug.repository;

import java.util.List;
import java.util.Map;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.ResultSetExtractor;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Component;

/**
 * SQL owned by KРУГ uses the explicit @krug@ schema marker. Replacing the
 * marker in the statement avoids changing search_path on pooled connections.
 */
@Component
public class KrugJdbc {
    private final JdbcTemplate jdbc;
    private final String schema;

    public KrugJdbc(JdbcTemplate jdbc, @Value("${krug.database.schema:public}") String schema) {
        if (!schema.matches("[A-Za-z_][A-Za-z0-9_]*"))
            throw new IllegalArgumentException("Invalid KRUG database schema");
        this.jdbc = jdbc;
        this.schema = "\"" + schema + "\"";
    }

    private String sql(String statement) {
        return statement.replace("@krug@", schema);
    }

    public <T> List<T> query(String statement, RowMapper<T> mapper, Object... args) {
        return jdbc.query(sql(statement), mapper, args);
    }

    public <T> T query(String statement, ResultSetExtractor<T> extractor, Object... args) {
        return jdbc.query(sql(statement), extractor, args);
    }

    public <T> T queryForObject(String statement, RowMapper<T> mapper, Object... args) {
        return jdbc.queryForObject(sql(statement), mapper, args);
    }

    public <T> T queryForObject(String statement, Class<T> type, Object... args) {
        return jdbc.queryForObject(sql(statement), type, args);
    }

    public List<Map<String,Object>> queryForList(String statement, Object... args) {
        return jdbc.queryForList(sql(statement), args);
    }

    public <T> List<T> queryForList(String statement, Class<T> type, Object... args) {
        return jdbc.queryForList(sql(statement), type, args);
    }

    public int update(String statement, Object... args) {
        return jdbc.update(sql(statement), args);
    }
}
