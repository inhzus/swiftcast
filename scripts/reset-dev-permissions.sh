#!/usr/bin/env bash
# Forgets every permission granted to the dev build (io.zunish.swiftcast.dev), to test
# first-run prompts. The release app's grants are left alone.
set -euo pipefail
tccutil reset All io.zunish.swiftcast.dev
