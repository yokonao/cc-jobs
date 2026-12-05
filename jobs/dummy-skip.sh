#!/usr/bin/env bash
# Contract: always reports "skipped" (exit 75), e.g. a precondition that is never met.
echo "precondition not met"
exit 75
