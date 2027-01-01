package dev.vthread.gateway;

import org.apache.hc.client5.http.io.HttpClientConnectionManager;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.core.env.Environment;
import org.springframework.test.context.ActiveProfiles;

import java.net.http.WebSocket;

import static org.assertj.core.api.Assertions.assertThat;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT)
@ActiveProfiles("test")
class GatewayApplicationTests {

    @Autowired
    private Environment environment;

    @Test
    @DisplayName("Should boot gateway with virtual threads enabled and Option C transport APIs available")
    void shouldBootWithVirtualThreadsAndOptionCTransportApis() {
        assertThat(environment.getProperty("spring.threads.virtual.enabled", Boolean.class))
                .isTrue();
        assertThat(HttpClientConnectionManager.class).isInterface();
        assertThat(WebSocket.class).isInterface();
        assertThat(Runtime.version().feature()).isGreaterThanOrEqualTo(21);
    }
}
