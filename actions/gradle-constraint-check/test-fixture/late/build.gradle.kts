// The floor on c is added after every project has been evaluated, and raises
// c from 1.0. The check must still remove it, and report it as needed.
plugins {
    `java-library`
}

repositories {
    maven { url = uri(rootDir.resolve("maven-repo")) }
}

dependencies {
    implementation("com.example:c:1.0")
}

gradle.projectsEvaluated {
    dependencies.constraints.add("implementation", "com.example:c:1.1")
}
