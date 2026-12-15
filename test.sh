#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/Tools/external.sh"
cd "$project_root"
# Login and model tests use isolated CLI fixtures. Ignore service credentials from the calling shell.
unset CODEX_HOME CODEX_API_KEY OPENAI_API_KEY ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN
unset GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_CLOUD_PROJECT CLAUDE_CONFIG_DIR GEMINI_CLI_HOME
Tests/Branding.sh
Tools/compiler.sh -whole-module-optimization -Onone -warnings-as-errors -D CHECK -profile-generate -profile-coverage-mapping \
    Sources/*/*.swift Tests/*.swift Tests/FolioCoreTests/*.swift -o Build/FolioTests
LLVM_PROFILE_FILE="$PWD/Build/suite.profraw" Build/FolioTests | tee Build/suite.log
grep -qx ALL_TESTS_PASSED Build/suite.log
xcrun llvm-profdata merge -sparse Build/suite.profraw -o Build/suite.profdata
xcrun llvm-cov report Build/FolioTests -instr-profile=Build/suite.profdata Sources | tee Build/coverage.txt
awk '$1 == "TOTAL" { passed = ($10 + 0 >= 80) } END { exit !passed }' Build/coverage.txt
