rootProject.name = "constraint-check-fixture"

// A subproject named root checks that its report does not overwrite the
// report of the root project.
include("root", "interacting", "late")
