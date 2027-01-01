package dev.vthread.gateway.common;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

class VtgHeadersTest {

    @Test
    @DisplayName("Should expose canonical X-Vtg-* diagnostic header names")
    void shouldExposeCanonicalHeaderNames() {
        List<String> headers = List.of(
                VtgHeaders.REQUEST_ID,
                VtgHeaders.PROVIDER,
                VtgHeaders.MODEL,
                VtgHeaders.FALLBACK_COUNT,
                VtgHeaders.CACHE_STATUS,
                VtgHeaders.MODEL_VERSION
        );

        assertThat(headers)
                .containsExactly(
                        "X-Vtg-Request-Id",
                        "X-Vtg-Provider",
                        "X-Vtg-Model",
                        "X-Vtg-Fallback-Count",
                        "X-Vtg-Cache-Status",
                        "X-Vtg-Model-Version"
                )
                .allSatisfy(header -> assertThat(header).startsWith(VtgHeaders.PREFIX));
    }
}
