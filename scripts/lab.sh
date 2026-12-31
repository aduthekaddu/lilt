#!/bin/bash
bash scripts/corefull.sh; rm -rf .lab/Package.swift .lab/Tests; bash scripts/perf.sh
