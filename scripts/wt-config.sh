#!/usr/bin/env bash
# wt-config.sh — Configuracion de worktrees de rshk-jsifenlib. La cargan
# wt-new.sh, wt-setup.sh y wt-rm.sh despues de wt-lib.sh (ver ahi el
# significado de cada variable y docs/worktrees.md).

WT_SCOPE="rshk-jsifenlib"
WT_LOCAL_FILES=("src/test/resources/test.properties")
# gradle/ (wrapper) esta gitignoreado y sin el ./gradlew no corre; build/ tiene
# el jar que el backend referencia por systemPath.
WT_CLONE_DIRS=(gradle build)
