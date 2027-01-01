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
COPY vthread-gateway/src ./vthread-gateway/src

RUN --mount=type=cache,target=/root/.m2 \
    chmod +x mvnw && \
    ./mvnw -B -pl vthread-gateway -am package -DskipTests && \
    mkdir -p /out && \
    find vthread-gateway/target -maxdepth 1 -name 'vthread-gateway-*.jar' ! -name '*.original' -exec cp {} /out/app.jar \;

FROM eclipse-temurin:21-jre-alpine AS runtime
LABEL org.opencontainers.image.title="vthread-gateway" \
      org.opencontainers.image.description="JDK 21 Virtual-Thread Multi-Protocol LLM Gateway" \
      org.opencontainers.image.licenses="Apache-2.0"

WORKDIR /app
RUN addgroup -S -g 1001 appgroup && \
    adduser -S -u 1001 -G appgroup appuser

COPY --from=build --link --chown=1001:1001 /out/app.jar /app/app.jar

USER 1001:1001
EXPOSE 8080 8081
ENTRYPOINT ["java", "-Dsun.net.inetaddr.ttl=5", "-jar", "/app/app.jar"]
