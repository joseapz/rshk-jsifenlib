#!/usr/bin/env bash
set -euo pipefail

# wt-setup.sh — Prepara un Git worktree YA CREADO (por Orca, por
# "git worktree add" o por wt-new.sh) para que corra igual que el checkout
# principal. Generico: identico en el superproyecto y en los submodulos; lo
# especifico de cada repo esta en scripts/wt-config.sh. Ver docs/worktrees.md.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WT_LOG_TAG="wt-setup"
# shellcheck source=wt-lib.sh
source "$SCRIPT_DIR/wt-lib.sh"
# shellcheck source=wt-config.sh
source "$SCRIPT_DIR/wt-config.sh"

DRY_RUN=0
NAME=""
NAME_EXPLICIT=0
PORTS_FROM=""
REPO_ROOT=""
WT_PATH=""
BASE_REF=""
REUSE_BRANCH=""
MOUNTED_SUBMODULES=()

on_exit() {
  local rc=$?
  release_ports_lock
  return "$rc"
}

usage() {
  cat <<'EOF'
wt-setup.sh — Prepara un Git worktree ya creado (p.ej. por Orca).

Uso:
  scripts/wt-setup.sh [--dry-run] [--name <nombre>] [--ports-from <archivo>] [<path_worktree>]

Opciones:
  -h | --help              Muestra esta ayuda y sale.
  --dry-run                No ejecuta nada, solo imprime las acciones que haria.
  --name <nombre>          Nombre para el host wt-<nombre>.localhost (default:
                           nombre del directorio del worktree, sin el prefijo
                           "<alcance>-"). Si ya hay .wt-env, actualiza su
                           host y conserva los puertos.
  --ports-from <archivo>   Copia ese .wt-env en vez de asignar puertos propios
                           (lo usa el superproyecto con sus submodulos).

Sin <path_worktree> usa el worktree del directorio actual. Segun
scripts/wt-config.sh: monta submodulos, copia archivos locales gitignoreados
(sin leerlos), clona directorios pesados, enlaza hermanos (../<repo>), asigna
puertos y host en .wt-env e instala dependencias si el lock difiere. Es
idempotente y se niega a correr en el checkout principal.

Setup de Orca:
  bash scripts/wt-setup.sh
EOF
}

parse_args() {
  local positional=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --dry-run) DRY_RUN=1 ;;
      --name)
        [[ $# -ge 2 ]] || fail "--name requiere un argumento."
        NAME="$2"
        NAME_EXPLICIT=1
        shift
        ;;
      --name=*) NAME="${1#*=}"; NAME_EXPLICIT=1 ;;
      --ports-from)
        [[ $# -ge 2 ]] || fail "--ports-from requiere un argumento."
        PORTS_FROM="$2"
        shift
        ;;
      --ports-from=*) PORTS_FROM="${1#*=}" ;;
      -*) fail "Opcion desconocida: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  [[ ${#positional[@]} -le 1 ]] \
    || fail "Demasiados argumentos. Uso: wt-setup.sh [--dry-run] [--name <nombre>] [--ports-from <archivo>] [<path_worktree>]"
  WT_PATH="${positional[0]:-$PWD}"
}

main() {
  trap on_exit EXIT
  parse_args "$@"
  wt_resolve_paths "$WT_PATH"
  [[ "$WT_PATH" != "$REPO_ROOT" ]] \
    || fail "'$WT_PATH' es el checkout principal; wt-setup.sh solo prepara worktrees secundarios."

  if [[ -z "$NAME" ]]; then
    NAME="$(basename "$WT_PATH")"
    NAME="${NAME#"$WT_SCOPE"-}"
  fi
  NAME="$(printf '%s' "$NAME" | tr -c 'A-Za-z0-9_-' '_')"

  info "Repo principal: $REPO_ROOT"
  info "Worktree: $WT_PATH"
  wt_prepare

  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "Dry-run OK. No se modifico nada."
  else
    print_ready_summary
  fi
}

main "$@"
