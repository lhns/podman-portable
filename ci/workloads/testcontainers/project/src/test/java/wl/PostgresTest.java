package wl;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.Statement;
import com.github.dockerjava.api.model.LogConfig;
import org.junit.jupiter.api.Test;
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.utility.DockerImageName;

@Testcontainers
class PostgresTest {
  @Container
  static final PostgreSQLContainer<?> PG = new PostgreSQLContainer<>(DockerImageName.parse("docker.io/library/postgres:16-alpine").asCompatibleSubstituteFor("postgres"));

  static {
    // WL_JSON_LOG=1: ask for the json-file log driver (podman maps it to k8s-file). Testcontainers waits for a log line,
    // and the engine's default driver (journald) returns no logs through the API.
    if (System.getenv("WL_JSON_LOG") != null) {
      PG.withCreateContainerCmdModifier(c -> c.getHostConfig().withLogConfig(new LogConfig(LogConfig.LoggingType.JSON_FILE)));
    }
  }

  @Test
  void select1() throws Exception {
    try (Connection c = DriverManager.getConnection(PG.getJdbcUrl(), PG.getUsername(), PG.getPassword());
         Statement s = c.createStatement();
         ResultSet r = s.executeQuery("SELECT 1")) {
      r.next();
      assertEquals(1, r.getInt(1));
    }
  }
}
