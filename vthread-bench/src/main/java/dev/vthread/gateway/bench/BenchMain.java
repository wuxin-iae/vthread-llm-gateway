package dev.vthread.gateway.bench;

/**
 * CLI entry point for vthread-llm-gateway reproducible benchmarks.
 */
public final class BenchMain {

    private BenchMain() {
    }

    public static String usage() {
        return "vthread-bench 0.1.0-SNAPSHOT (benchmark scenarios will be added in M2-M4)";
    }

    public static void main(String[] args) {
        System.out.println(usage());
    }
}
