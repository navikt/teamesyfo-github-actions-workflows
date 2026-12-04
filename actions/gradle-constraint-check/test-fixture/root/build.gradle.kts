plugins {
    `java-library`
}

dependencies {
    implementation("org.apache.kafka:kafka-clients:4.2.0")
    constraints {
        // Has no effect: Kafka already pulls in a newer version.
        implementation("at.yawk.lz4:lz4-java:1.10.0") {
            because("Floor that the check reports as removable")
        }
    }
}
