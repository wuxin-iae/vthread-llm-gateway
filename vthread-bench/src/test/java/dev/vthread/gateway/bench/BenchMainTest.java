package dev.vthread.gateway.bench;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class BenchMainTest {

    @Test
    @DisplayName("Should report benchmark harness usage banner")
    void shouldReportUsageBanner() {
        assertThat(BenchMain.usage())
                .contains("vthread-bench")
                .contains("0.1.0-SNAPSHOT");
    }
}
