package dev.vthread.gateway.common;

/**
 * Canonical diagnostic HTTP response headers emitted by vthread-llm-gateway.
 */
public final class VtgHeaders {

    public static final String PREFIX = "X-Vtg-";
    public static final String REQUEST_ID = "X-Vtg-Request-Id";
    public static final String PROVIDER = "X-Vtg-Provider";
    public static final String MODEL = "X-Vtg-Model";
    public static final String FALLBACK_COUNT = "X-Vtg-Fallback-Count";
    public static final String CACHE_STATUS = "X-Vtg-Cache-Status";
    public static final String MODEL_VERSION = "X-Vtg-Model-Version";

    private VtgHeaders() {
    }
}
