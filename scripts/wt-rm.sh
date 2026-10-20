#!/usr/bin/env bash
set -euo pipefail

# wt-rm.sh — Elimina un worktree de este repo, incluidos los worktrees
# anidados de submodulos que haya montado, y opcionalmente su rama.
# Generico: identico en el superproyecto y en los submodulos. Ver
# docs/worktrees.md.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WT_LOG_TAG="wt-rm"
# shellcheck source=wt-lib.sh
source "$SCRIPT_DIR/wt-lib.sh"
# shellcheck source=wt-config.sh
source "$SCRIPT_DIR/wt-config.sh"

DRY_RUN=0
FORCE=0
DELETE_BRANCH=0
TARGET=""
REPO_ROOT=""
WT_PATH=""
BRANCH=""

usage() {
  cat <<'EOF'
wt-rm.sh — Elimina un worktree de este repo (y sus submodulos anidados).

Uso:
  scripts/wt-rm.sh [--dry-run] [--force] [--delete-branch] <nombre|path>

Opciones:
  -h | --help       Muestra esta ayuda y sale.
  --dry-run         No ejecuta nada, solo imprime las acciones que haria.
  --force           Fuerza "git worktree remove" (descarta cambios sin
                    commitear en el worktree y en los submodulos anidados).
  --delete-branch   Borra la rama con "git branch -d" (nunca -D). Si no esta
                    mergeada, avisa y sigue.

<nombre|path>: el nombre usado en wt-new.sh o un path listado en
'git worktree list'. Se niega a eliminar el checkout principal. Sin --force,
un cambio sin commitear en el worktree o en un submodulo anidado, o un commit
de un submodulo anidado sin ninguna rama, tag ni ref remota (detached HEAD), rechaza la
operacion antes de eliminar nada.
EOF
}

parse_args() {
  local positional=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --dry-run) DRY_RUN=1 ;;
      --force) FORCE=1 ;;
      --delete-branch) DELETE_BRANCH=1 ;;
      -*) fail "Opcion desconocida: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  [[ ${#positional[@]} -eq 1 ]] \
    || fail "Uso: wt-rm.sh [--dry-run] [--force] [--delete-branch] <nombre|path>"
  TARGET="${positional[0]}"
}

# Resuelve el worktree objetivo, valida que este registrado en este repo y
# carga su rama.
resolve_target() {
  local logical candidate line current=""
  # Un nombre sin "/" se busca primero en el contenedor (como lo imprimio
  # wt-new.sh), aunque exista un directorio homonimo en el cwd; "." y ".."
  # son paths. Si no esta en el contenedor, un directorio relativo vale.
  if [[ "$TARGET" == */* || "$TARGET" == . || "$TARGET" == .. ]]; then
    logical="$TARGET"
  elif [[ -d "$(wt_dir_for "$TARGET")" || ! -d "$TARGET" ]]; then
    logical="$(wt_dir_for "$TARGET")"
  else
    logical="$TARGET"
  fi
  [[ -d "$logical" ]] || fail "No existe el worktree '$TARGET' (se esperaba: $logical). Ver 'git worktree list'."
  candidate="$(canon "$logical")"
  [[ "$candidate" != "$REPO_ROOT" ]] || fail "No se puede eliminar el checkout principal."

  local found=0
  while IFS= read -r line; do
    case "$line" in
      worktree\ *)
        current="$(canon "${line#worktree }" || true)"
        [[ "$current" == "$candidate" ]] && found=1
        ;;
      branch\ refs/heads/*)
        [[ "$current" == "$candidate" ]] && BRANCH="${line#branch refs/heads/}"
        ;;
    esac
  done < <(git -C "$REPO_ROOT" worktree list --porcelain)
  [[ "$found" -eq 1 ]] || fail "No es un worktree registrado de este repo: '$candidate'."
  WT_PATH="$candidate"
}

force_flags() {
  [[ "$FORCE" -eq 1 ]] && printf '%s' "--force"
  return 0
}

# HEAD de los demas worktrees del repo del submodulo $1 (excluye el propio):
# un commit que otro worktree sostiene no se pierde al eliminar este. Un
# worktree cuyo directorio ya no existe ("prunable") no cuenta: git worktree
# prune lo descarta junto con su HEAD.
other_worktree_heads() {
  local self line cur=""
  self="$(canon "$1")" || return 0
  while IFS= read -r line; do
    case "$line" in
      worktree\ *) cur="$(canon "${line#worktree }" 2>/dev/null || true)" ;;
      HEAD\ *)
        [[ -z "$cur" || "$cur" == "$self" || "${line#HEAD }" =~ ^0+$ ]] || printf '%s\n' "${line#HEAD }"
        ;;
    esac
  done < <(git -C "$1" worktree list --porcelain 2>/dev/null </dev/null)
}

# Antes de tocar nada: sin --force, un cambio sin commitear (en el worktree
# o en un submodulo anidado) rechaza la operacion completa, sin dejarla a
# medias.
check_clean() {
  [[ "$FORCE" -eq 0 ]] || return 0
  local sha path others dirty=() orphan=()
  [[ -n "$(git -C "$WT_PATH" status --porcelain --ignore-submodules=all 2>/dev/null)" ]] && dirty+=(".")
  while IFS=$'\t' read -r -u 3 sha path; do
    [[ -n "$path" && -e "$WT_PATH/$path/.git" ]] || continue
    [[ -n "$(git -C "$WT_PATH/$path" status --porcelain 2>/dev/null </dev/null)" ]] && dirty+=("$path")
    # Commits hechos en detached HEAD: "git worktree remove" borra el HEAD y
    # el reflog del worktree anidado, y quedarian sin ninguna referencia. El
    # commit que registra el gitlink commiteado ya lo conserva el superproyecto.
    [[ "$(git -C "$WT_PATH/$path" rev-parse HEAD 2>/dev/null </dev/null)" == "$(git -C "$WT_PATH" rev-parse "HEAD:$path" 2>/dev/null </dev/null)" ]] && continue
    # Tambien lo conserva el HEAD de otro worktree del mismo submodulo.
    others="$(other_worktree_heads "$WT_PATH/$path")"
    # shellcheck disable=SC2086 # los SHA no llevan espacios
    [[ -n "$(git -C "$WT_PATH/$path" rev-list -n 1 HEAD --not --branches --tags --remotes $others 2>/dev/null </dev/null)" ]] && orphan+=("$path")
  done 3< <(git -C "$WT_PATH" ls-files -s 2>/dev/null | awk '$1 == "160000" { print $2"\t"$4 }')
  if [[ ${#dirty[@]} -gt 0 ]]; then
    fail "Hay cambios sin commitear en: ${dirty[*]} (dentro de $WT_PATH). No se elimino nada; usa --force para descartarlos."
  fi
  if [[ ${#orphan[@]} -gt 0 ]]; then
    fail "Hay commits sin ninguna rama, tag ni ref remota (detached HEAD) en el submodulo: ${orphan[*]} (dentro de $WT_PATH). No se elimino nada; para conservarlos crea una rama (git -C <submodulo> switch -c <rama>) o usa --force para perderlos."
  fi
}

# "git worktree remove" no elimina un worktree con submodulos: primero se
# eliminan los worktrees anidados (.git apuntando a ".../worktrees/...").
remove_nested_submodules() {
  local sha path sub_dir sub_main out flag
  flag="$(force_flags)"
  while IFS=$'\t' read -r sha path; do
    [[ -n "$path" ]] || continue
    sub_dir="$WT_PATH/$path"
    [[ -f "$sub_dir/.git" ]] || continue
    grep -q "/worktrees/" "$sub_dir/.git" 2>/dev/null || continue
    sub_main="$(repo_main_checkout "$sub_dir")" || continue

    if [[ "$DRY_RUN" -eq 1 ]]; then
      info "[dry-run] git -C $sub_main worktree remove $flag $sub_dir"
      continue
    fi
    out="$(git -C "$sub_main" worktree remove ${flag:+"$flag"} "$sub_dir" 2>&1)" \
      || fail "No se pudo eliminar el submodulo anidado '$path' (cambios sin commitear? usa --force):
$out"
    git -C "$sub_main" worktree prune
    # El gitlink del superproyecto espera al menos el directorio vacio; sin
    # el, "git worktree remove" del worktree principal lo ve como borrado.
    mkdir -p "$sub_dir"
    info "Submodulo anidado eliminado: $path"
  done < <(git -C "$WT_PATH" ls-files -s 2>/dev/null | awk '$1 == "160000" { print $2"\t"$4 }')
}

remove_worktree() {
  local out flag
  flag="$(force_flags)"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "[dry-run] git -C $REPO_ROOT worktree remove $flag $WT_PATH"
    return 0
  fi
  out="$(git -C "$REPO_ROOT" worktree remove ${flag:+"$flag"} "$WT_PATH" 2>&1)" \
    || fail "No se pudo eliminar el worktree (cambios sin commitear? usa --force):
$out"
  git -C "$REPO_ROOT" worktree prune
}

maybe_delete_branch() {
  [[ "$DELETE_BRANCH" -eq 1 ]] || return 0
  if [[ -z "$BRANCH" ]]; then
    info "AVISO: el worktree estaba en detached HEAD; no hay rama que borrar."
    return 0
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "[dry-run] git -C $REPO_ROOT branch -d $BRANCH"
    return 0
  fi
  local out
  if ! out="$(git -C "$REPO_ROOT" branch -d "$BRANCH" 2>&1)"; then
    warn "no se pudo borrar la rama '$BRANCH' (no mergeada?): $out"
    return 0
  fi
  info "Rama '$BRANCH' eliminada."
}

main() {
  parse_args "$@"
  REPO_ROOT="$(repo_main_checkout "$SCRIPT_DIR")" \
    || fail "No se pudo resolver el checkout principal desde $SCRIPT_DIR."
  resolve_target
  check_clean
  info "Eliminando worktree: $WT_PATH"
  remove_nested_submodules
  remove_worktree
  maybe_delete_branch
  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "Dry-run OK. No se elimino nada."
  else
    info "Worktree eliminado: $WT_PATH"
  fi
}

main "$@"
