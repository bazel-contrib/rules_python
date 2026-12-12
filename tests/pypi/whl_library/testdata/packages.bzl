"""The packages that this logical testdata hub repo contains and their extras."""

# The values are the extras that are requested in the hub, the `pkg` package
# does not provide the `nope` extra.
packages = {
    "consumer": [],
    "optional_dep": [],
    "pkg": [
        "nope",
        "optional",
    ],
}

# The dependencies use the `pkg` targets of the other whl repositories.
deps_without_extras = False
