# Git worktrees de rshk-jsifenlib

Scripts para crear un worktree de esta librería sin el superproyecto. El worktree del superproyecto de facturapp también monta este repo y lo prepara con estos mismos scripts.

```bash
bash scripts/wt-new.sh feat                 # crea ../../facturapp-worktrees/rshk-jsifenlib-feat
bash scripts/wt-setup.sh                    # prepara un worktree ya creado (setup de Orca)
bash scripts/wt-rm.sh [--force] [--delete-branch] feat
```

Todos aceptan `--dry-run` y `--help`.

Lo que prepara (`scripts/wt-config.sh`):

- Copia `src/test/resources/test.properties` del checkout principal sin leerlo.
- Clona con `cp -Rc` (APFS, copy-on-write) `gradle/`, porque el wrapper está gitignoreado y sin él `./gradlew` no corre, y `build/`, que tiene el jar que el backend referencia por `systemPath`.

No tiene servidor ni puertos.

`wt-lib.sh`, `wt-new.sh`, `wt-setup.sh` y `wt-rm.sh` son copias idénticas de los del superproyecto de facturapp: modificarlos allá y copiarlos acá. Sus tests y la explicación completa están en el `docs/worktrees.md` del superproyecto.
