plugins {
    id("java")
}

// The reconciliation (D16): a one-off ECS task, run as the last step of every session before
// the destroy, that checks the project's invariant across the three stores (SOLD seats in
// DynamoDB = PAID orders = held captures = tickets, 0 double-sold) and exits 0, 1 or 2.
// Plain Java, packaged like the Lambdas (a flat lib/ directory, no Spring): it is a report
// that runs once and exits, so a container's startup is all it would add.
dependencies {
    compileOnly(libs.lombok)
    annotationProcessor(libs.lombok)

    implementation(project(":common"))

    implementation(platform(libs.aws.sdk.bom))
    implementation(libs.aws.sdk.dynamodb)
    implementation(libs.aws.sdk.url.connection.client)

    implementation(platform("org.springframework.boot:spring-boot-dependencies:${libs.versions.springBoot.get()}"))
    implementation(libs.postgresql)
    // @NullMarked on the package (package-info.java); the version is the Spring BOM's, as in the starters.
    compileOnly("org.jspecify:jspecify")

    testImplementation(platform(libs.junit.bom))
    testImplementation(libs.bundles.testing)
    testRuntimeOnly("org.junit.platform:junit-platform-launcher")

    testImplementation(platform(libs.testcontainers.bom))
    testImplementation(libs.testcontainers.postgresql)
    testImplementation(libs.testcontainers.junit.jupiter)
}

// Same reasoning as the Lambda modules: the task makes a handful of DynamoDB calls, so the
// SDK's Apache 5 and Netty stacks would only add jars and start-up time.
configurations.all {
    exclude(group = "software.amazon.awssdk", module = "apache5-client")
    exclude(group = "software.amazon.awssdk", module = "netty-nio-client")
}

// The IT applies the services' real Flyway migrations, so the queries are checked against the
// schema they will meet, not a copy of it.
tasks.test {
    systemProperty("checkout.migrations", rootProject.file("checkout-payment-service/src/main/resources/db/migration").path)
    systemProperty("ticketing.migrations", rootProject.file("ticket-issuance-service/src/main/resources/db/migration").path)
}

// Stages the jar and its runtime classpath into build/task/lib for the Docker build, as the
// Lambda modules do (see hold-cleanup-lambda/build.gradle.kts for the Sync-not-Copy reason).
val stageTaskLib = tasks.register<Sync>("stageTaskLib") {
    group = "build"
    description = "Stages this module's jar and runtime classpath into build/task/lib for the Docker build."

    into(layout.buildDirectory.dir("task/lib"))
    from(tasks.jar)
    from(provider { configurations.runtimeClasspath.get() })
}

tasks.named("assemble") {
    dependsOn(stageTaskLib)
}
