#!/usr/bin/env bash
# What vendor.yaml runs: the verifier, and the proof that it can fail.
set -euo pipefail
tools/verify-vendor
tools/verify-vendor --canary
