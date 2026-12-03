// Fixture for actions/gradle-constraint-check. kafka-clients 4.2.0 pulls in
// at.yawk.lz4:lz4-java 1.10.1 and org.xerial.snappy:snappy-java 1.1.10.7.
plugins {
    `java-library`
}

repositories {
    mavenCentral()
}

dependencies {
    implementation("org.apache.kafka:kafka-clients:4.2.0")
    constraints {
        // Has no effect: Kafka already pulls in a newer version.
        implementation("at.yawk.lz4:lz4-java:1.10.0") {
            because("Floor that the check reports as removable")
        }
        // Raises the version: Kafka pulls in 1.1.10.7.
        implementation("org.xerial.snappy:snappy-java:1.1.10.8") {
            because("Floor that the check reports as needed")
        }
    }
}
