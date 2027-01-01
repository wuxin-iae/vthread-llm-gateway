# syntax=docker/dockerfile:1

FROM eclipse-temurin:21-jdk-alpine AS build
WORKDIR /src

COPY mvnw ./
COPY .mvn ./.mvn
COPY pom.xml ./
COPY vthread-common/pom.xml ./vthread-common/pom.xml
COPY vthread-mock-llm/pom.xml ./vthread-mock-llm/pom.xml
COPY vthread-gateway/pom.xml ./vthread-gateway/pom.xml
COPY vthread-bench/pom.xml ./vthread-bench/pom.xml

COPY vthread-common/src ./vthread-common/src
COPY vthread-mock-llm/src ./vthread-mock-llm/src

RUN --mount=type=cache,target=/root/.m2 \
    chmod +x mvnw && \
    ./mvnw -B -pl vthread-mock-llm -am package -DskipTests && \
    mkdir -p /out && \
    find vthread-mock-llm/target -maxdepth 1 -name 'vthread-mock-llm-*.jar' ! -name '*.original' -exec cp {} /out/app.jar \;

FROM eclipse-temurin:21-jre-alpine AS runtime
LABEL org.opencontainers.image.title="vthread-mock-llm" \
      org.opencontainers.image.description="Controllable-latency mock LLM upstream cluster" \
      org.opencontainers.image.licenses="Apache-2.0"

WORKDIR /app
RUN addgroup -S -g 1001 appgroup && \
    adduser -S -u 1001 -G appgroup appuser

COPY --from=build --link --chown=1001:1001 /out/app.jar /app/app.jar

USER 1001:1001
EXPOSE 8090 8091
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
