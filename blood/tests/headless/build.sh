#!/bin/sh
# Builds the headless renderer on Linux. Needs clang, FreeType and libpng. Run from blood/.
set -e
mkdir -p target
if [ ! -f target/libDrum.a ] || [ -n "$(find . -maxdepth 1 -name '*.blood' -newer target/libDrum.a)" ]; then
    blood build drum.abi_open --emit staticlib --emit-header target/Drum.h --opt s -o target/libDrum.a
fi
clang++ -std=c++20 -O2 -Wall -Wno-unknown-attributes -Itarget -Itests/headless -Itests/headless/shim $(pkg-config --cflags freetype2 libpng) \
    tests/headless/render.cpp target/libDrum.a -o target/render $(pkg-config --libs freetype2 libpng) -lpthread -lm
