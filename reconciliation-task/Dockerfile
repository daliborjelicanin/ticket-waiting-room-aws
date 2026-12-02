# syntax=docker/dockerfile:1

# The reconciliation task (D16): run once, inside the VPC, as the last step of a session.
# Same base as the Lambda images; no Spring, so no layered jar to split.
FROM eclipse-temurin:26-jre

WORKDIR /app

# Staged by the `stageTaskLib` Sync task: the jar plus its runtime classpath, flat.
COPY build/task/lib/ ./lib/

# Non-root; nothing writes outside /tmp.
USER 1001:1001

# C1 only: the task runs for seconds, so C2 never repays its compile time. Exec form, so the
# JVM, not a shell, expands the classpath wildcard and receives the task's stop signal.
ENTRYPOINT ["java", "-XX:+TieredCompilation", "-XX:TieredStopAtLevel=1", "-cp", "/app/lib/*", "com.ticketwaitingroom.reconciliation.ReconciliationTask"]
