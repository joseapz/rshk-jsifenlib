#!/usr/bin/env bash
set -euo pipefail

# wt-new.sh — Crea un Git worktree de este repo y lo deja listo para trabajar.
# Generico: identico en el superproyecto y en los submodulos; lo especifico
# de cada repo esta en scripts/wt-config.sh. Ver docs/worktrees.md.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WT_LOG_TAG="wt-new"
# shellcheck source=wt-lib.sh
source "$SCRIPT_DIR/wt-lib.sh"
# shellcheck source=wt-config.sh
source "$SCRIPT_DIR/wt-config.sh"

DRY_RUN=0
OPEN_EDITOR=0
BASE_REF=""
NAME=""
DESC=""
NRO=""
BRANCH=""
REUSE_BRANCH=""
REPO_ROOT=""
WT_PATH=""
PORTS_FROM=""
MOUNTED_SUBMODULES=()
# 1 una vez creado el worktree: un fallo posterior lo deja a medio armar.
WT_CREATED=0

on_exit() {
  local rc=$?
  release_ports_lock
  if [[ "$rc" -ne 0 && "$WT_CREATED" -eq 1 ]]; then
    echo "[wt-new] El worktree quedo a medio armar en $WT_PATH. Para eliminarlo: bash scripts/wt-rm.sh --force $WT_PATH" >&2
  fi
  return "$rc"
}

usage() {
  cat <<'EOF'
wt-new.sh — Crea un Git worktree de este repo y lo deja listo para trabajar.

Uso:
  scripts/wt-new.sh [--base <ref>] [--dry-run] [--open] <nro_issue|nombre> [descripcion]

Opciones:
  -h | --help     Muestra esta ayuda y sale.
  --dry-run       No ejecuta nada, solo imprime las acciones que haria.
  --open          Abre el worktree en VS Code (`code`) al terminar.
  --base <ref>    Ref base de la rama nueva (default: rama actual del
                  checkout principal). Error si se reutilizaria una rama
                  existente.

Rama:
  - Numerico    -> "<nro>_<descripcion>" (descripcion opcional: espacios -> "_",
                   minusculas; se pide si hay terminal y no se paso).
  - No numerico -> el nombre recibido. Solo [A-Za-z0-9_-].
  - Reutiliza una rama local con el nombre exacto, o que empiece con "<nro>_".

Ubicacion: <padre del superproyecto>/<superproyecto>-worktrees/<alcance>-<nombre>
(WT_BASE_DIR la cambia). Despues prepara el worktree igual que wt-setup.sh:
submodulos, archivos locales, dependencias, puertos y host (.wt-env).
Para eliminarlo: scripts/wt-rm.sh <nombre>
EOF
}

# Lee una entrada si hay terminal; sin terminal (Orca, agentes) deja vacio.
read_input() {
  local prompt="$1" var="$2" val=""
  if [[ -t 0 ]]; then
    read -r -p "$prompt" val || val=""
  fi
  printf -v "$var" '%s' "$val"
}

parse_args() {
  local positional=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --dry-run) DRY_RUN=1 ;;
      --open) OPEN_EDITOR=1 ;;
      --base)
        [[ $# -ge 2 ]] || fail "--base requiere un argumento."
        BASE_REF="$2"
        shift
        ;;
      --base=*) BASE_REF="${1#*=}" ;;
      -*) fail "Opcion desconocida: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  [[ ${#positional[@]} -le 2 ]] \
    || fail "Demasiados argumentos. Uso: wt-new.sh [--base <ref>] [--dry-run] [--open] <nro_issue|nombre> [descripcion]"
  NAME="${positional[0]:-}"
  DESC="${positional[1]:-}"
}

validate_name() {
  [[ -n "$NAME" ]] || fail "El nombre del worktree (o nro de issue) es obligatorio."
  [[ "$NAME" =~ ^[A-Za-z0-9_-]+$ ]] || fail "Nombre invalido: '$NAME'. Solo letras, numeros, - y _."
  [[ "$NAME" != -* ]] || fail "El nombre no puede empezar con '-'."
}

resolve_branch_name() {
  if [[ "$NAME" =~ ^[0-9]+$ ]]; then
    NRO="$NAME"
    [[ -n "$DESC" ]] || read_input "Descripcion corta (opcional, Enter para omitir): " DESC
    local desc
    desc="$(printf '%s' "$DESC" | tr '[:upper:]' '[:lower:]')"
    desc="${desc// /_}"
    if [[ -n "$desc" ]]; then
      [[ "$desc" =~ ^[A-Za-z0-9_-]+$ ]] \
        || fail "La descripcion '$DESC' solo puede tener letras, numeros, espacios, - o _."
      BRANCH="${NRO}_${desc}"
    else
      BRANCH="$NRO"
    fi
  else
    [[ -z "$DESC" ]] || warn "la descripcion '$DESC' solo se usa con un nro de issue; la rama es '$NAME'."
    BRANCH="$NAME"
  fi
}

find_reusable_branch() {
  local branch matches=()
  while IFS= read -r branch; do
    if [[ -n "$NRO" ]]; then
      [[ "$branch" == "$NRO" || "$branch" == "$NRO"_* ]] && matches+=("$branch")
    elif [[ "$branch" == "$BRANCH" ]]; then
      matches+=("$branch")
    fi
  done < <(git -C "$REPO_ROOT" branch --format='%(refname:short)')

  if [[ ${#matches[@]} -eq 1 ]]; then
    REUSE_BRANCH="${matches[0]}"
    BRANCH="$REUSE_BRANCH"
    info "Reutilizando rama local existente: $REUSE_BRANCH"
  elif [[ ${#matches[@]} -gt 1 ]]; then
    local i sel=""
    info "Hay varias ramas locales que coinciden:"
    for i in "${!matches[@]}"; do
      echo "  $((i + 1))) ${matches[$i]}"
    done
    read_input "Numero de rama (1-${#matches[@]}): " sel
    if [[ ! "$sel" =~ ^[0-9]+$ ]] || ((sel < 1 || sel > ${#matches[@]})); then
      fail "Seleccion invalida: '$sel' (sin terminal, pasa el nombre exacto de la rama)."
    fi
    REUSE_BRANCH="${matches[$((sel - 1))]}"
    BRANCH="$REUSE_BRANCH"
  fi
}

create_worktree() {
  local out
  if [[ "$DRY_RUN" -eq 1 ]]; then
    if [[ -n "$REUSE_BRANCH" ]]; then
      info "[dry-run] git -C $REPO_ROOT worktree add $WT_PATH $REUSE_BRANCH"
    else
      info "[dry-run] git -C $REPO_ROOT worktree add -b $BRANCH $WT_PATH $BASE_REF"
    fi
    return 0
  fi
  mkdir -p "$(dirname "$WT_PATH")"
  if [[ -n "$REUSE_BRANCH" ]]; then
    out="$(git -C "$REPO_ROOT" worktree add "$WT_PATH" "$REUSE_BRANCH" 2>&1)" \
      || fail "git worktree add fallo:
$out"
  else
    out="$(git -C "$REPO_ROOT" worktree add -b "$BRANCH" "$WT_PATH" "$BASE_REF" 2>&1)" \
      || fail "git worktree add fallo:
$out"
  fi
  WT_CREATED=1
  WT_PATH="$(canon "$WT_PATH")"
}

open_in_editor() {
  if ! command -v code >/dev/null 2>&1; then
    info "AVISO: 'code' no esta en el PATH. Abrilo manualmente: code $WT_PATH"
    return 0
  fi
  run_cmd code "$WT_PATH"
}

main() {
  trap on_exit EXIT
  parse_args "$@"
  REPO_ROOT="$(repo_main_checkout "$SCRIPT_DIR")" \
    || fail "No se pudo resolver el checkout principal desde $SCRIPT_DIR."
  info "Repo principal: $REPO_ROOT"

  [[ -n "$NAME" ]] || read_input "Nro de issue o nombre de worktree: " NAME
  validate_name
  resolve_branch_name

  WT_PATH="$(wt_dir_for "$NAME")"
  [[ ! -e "$WT_PATH" ]] || fail "El path del worktree ya existe: $WT_PATH"

  find_reusable_branch
  if [[ -n "$REUSE_BRANCH" && -n "$BASE_REF" ]]; then
    fail "--base $BASE_REF no aplica: ya existe la rama local '$REUSE_BRANCH' y se reutilizaria. Quita --base o usa otro nombre."
  fi
  if [[ -z "$REUSE_BRANCH" ]]; then
    if [[ -z "$BASE_REF" ]]; then
      BASE_REF="$(git -C "$REPO_ROOT" symbolic-ref --short HEAD 2>/dev/null \
        || git -C "$REPO_ROOT" rev-parse HEAD)"
    fi
    git -C "$REPO_ROOT" rev-parse --verify --quiet "$BASE_REF^{commit}" >/dev/null \
      || fail "La ref base '$BASE_REF' no existe. Usa --base <ref>."
  fi
  info "Rama: $BRANCH. Worktree: $WT_PATH. Base: ${REUSE_BRANCH:-$BASE_REF}."

  # Antes de crear el worktree: si este repo es un submodulo absorbido, el
  # worktree nuevo heredaria su core.worktree compartido.
  migrate_worktree_config "$REPO_ROOT"
  create_worktree
  wt_prepare

  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "Dry-run OK. No se creo nada."
  else
    print_ready_summary
    echo "  Rama: $BRANCH (para borrarla al eliminar: wt-rm.sh --delete-branch)"
  fi
  if [[ "$OPEN_EDITOR" -eq 1 ]]; then
    open_in_editor
  fi
}

main "$@"
