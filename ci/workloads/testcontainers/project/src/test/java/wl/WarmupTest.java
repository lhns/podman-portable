package wl;

import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;

// No Docker: prepare.ps1 runs it once so the surefire JUnit platform provider is in the offline Maven repo.
class WarmupTest {
  @Test
  void warm() { assertTrue(true); }
}
