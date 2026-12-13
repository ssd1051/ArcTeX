#!/bin/bash
# Source this file to isolate build and test artifacts from the user's home.
project_root="$(cd -P "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
build="$project_root/Build"
export HOME="$build/home"
export CFFIXED_USER_HOME="$HOME" TMPDIR="$build/temp/"
export CLANG_MODULE_CACHE_PATH="$build/Modules" SWIFT_MODULE_CACHE_PATH="$build/Modules"
export XDG_CACHE_HOME="$HOME/Library/Caches"
export TECTONIC_CACHE_DIR="$build/PortableTests/Home/Library/Caches/TectonicProject.Tectonic"
mkdir -p "$HOME" "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$XDG_CACHE_HOME" "$TECTONIC_CACHE_DIR"
