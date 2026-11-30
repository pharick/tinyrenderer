#!/bin/sh

NAME="tinyrenderer"
FLAGS="-out:build/${NAME} -collection:tr=src -vet -strict-style -warnings-as-errors"

# Odin's runtime and core:sys/darwin/ObjectiveC both link libobjc, and Apple's linker
# warns about the duplicate -lobjc. Harmless, so silence it.
if [ "$(uname)" = "Darwin" ]; then
    FLAGS="${FLAGS} -extra-linker-flags:-Wl,-no_warn_duplicate_libraries"
fi
DEBUG_FLAGS="${FLAGS} -debug -sanitize:address"
RELEASE_FLAGS="${FLAGS} -o:speed"

mkdir -p build

if [ "$1" = "release" ]; then
    odin build src ${RELEASE_FLAGS}
else
    odin build src ${DEBUG_FLAGS}
fi
