// com.example:a 2.0 depends on com.example:b 1.0, and a 1.0 has no
// dependencies. Without the floor on a, b leaves the graph. The floor on b is
// still needed while the floor on a is in place.
plugins {
    `java-library`
}

repositories {
    maven { url = uri(rootDir.resolve("maven-repo")) }
}

dependencies {
    implementation("com.example:a:1.0")
    constraints {
        implementation("com.example:a:2.0") {
            because("Raises a from 1.0")
        }
        implementation("com.example:b:1.1") {
            because("Raises b from 1.0 while a 2.0 is selected")
        }
    }
}
