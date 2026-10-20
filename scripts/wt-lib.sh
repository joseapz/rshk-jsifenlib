#!/usr/bin/env bash
# wt-lib.sh — Motor generico de worktrees: funciones compartidas por
# scripts/wt-new.sh, wt-setup.sh, wt-rm.sh y wt-serve.sh.
#
# ESTE ARCHIVO ES IDENTICO en el superproyecto y en los submodulos backend,
# frontend y rshk-jsifenlib (igual que wt-new.sh, wt-setup.sh y wt-rm.sh); lo
# especifico de cada repo vive en scripts/wt-config.sh. Al cambiarlo, copiarlo
# a los cuatro repos: scripts/tests/wt-worktrees.test.sh del superproyecto
# verifica que sigan iguales.
#
# Se carga con "source"; no se ejecuta solo. El script que lo carga define
# WT_LOG_TAG antes y carga despues scripts/wt-config.sh, que sobrescribe la
# configuracion de abajo. Globales que usan las funciones: REPO_ROOT, WT_PATH,
# NAME, DRY_RUN, BASE_REF, REUSE_BRANCH, PORTS_FROM y MOUNTED_SUBMODULES.

WT_LOG_TAG="${WT_LOG_TAG:-wt}"

# --- Configuracion por repo (la sobrescribe scripts/wt-config.sh) -------------

# Nombre del alcance: prefijo del directorio del worktree y de .wt-env.
WT_SCOPE=""
# Archivos locales gitignoreados que se copian del checkout principal (globs
# relativos a la raiz del repo). Se copian sin leerlos ni mostrarlos.
WT_LOCAL_FILES=()
# Directorios que se clonan del checkout principal (APFS clonefile).
WT_CLONE_DIRS=()
# Directorios hermanos del repo ("../<nombre>") que el worktree necesita: si
# no existen junto al worktree, se enlazan al hermano del checkout principal.
WT_SIBLING_LINKS=()
# Puertos del worktree, "CLAVE:base". El slot n (>= 1) usa base + n * paso.
WT_PORT_SPECS=()
# Dependencias, "lockfile|comando|directorio": el comando corre en el worktree
# si el lockfile difiere del checkout principal o si falta el directorio.
WT_DEP_CHECKS=()
# 1 en el superproyecto: monta los submodulos como worktrees anidados y
# delega en su setup (WT_SUBMODULE_SETUP, relativo a cada submodulo).
WT_MOUNT_SUBMODULES=0
WT_SUBMODULE_SETUP="scripts/wt-setup.sh"
# Lineas extra del resumen final (p.ej. advertencias sobre recursos compartidos).
WT_SUMMARY_NOTES=()

WT_ENV_FILE=".wt-env"
WT_PORT_STEP=10
WT_MAX_SLOTS=40
WT_PORTS_LOCK_NAME="wt-ports.lock"
WT_PORTS_LOCK_STALE_MINUTES=2
# Path del lock mientras este proceso lo tiene; on_exit lo libera.
WT_PORTS_LOCK_HELD=""

# --- Utilidades ---------------------------------------------------------------

fail() {
  echo "[$WT_LOG_TAG] ERROR: $1" >&2
  exit 1
}

info() {
  echo "[$WT_LOG_TAG] $1"
}

warn() {
  echo "[$WT_LOG_TAG] AVISO: $1" >&2
}

# Ejecuta un comando (o solo lo imprime si es un --dry-run).
run_cmd() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "[dry-run] $*"
  else
    "$@"
  fi
}

# Forma fisica de un directorio (macOS resuelve /tmp y /var a /private/...).
canon() {
  (cd "$1" 2>/dev/null && pwd -P) || return 1
}

wt_env_value() {
  sed -n "s/^$2=//p" "$1"
}

# Sin lsof no se puede saber si un puerto esta ocupado: se avisa una vez y se
# asume libre.
WT_LSOF_WARNED=0
port_in_use() {
  if ! command -v lsof >/dev/null 2>&1; then
    if [[ "$WT_LSOF_WARNED" -eq 0 ]]; then
      warn "no se encontro 'lsof'; no se verifica si los puertos estan ocupados."
      WT_LSOF_WARNED=1
    fi
    return 1
  fi
  lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1
}

# --- Resolucion de rutas ------------------------------------------------------

# Imprime el checkout principal del repo que contiene <dir>. No se usa
# "git worktree list": en un submodulo absorbido (.git/modules/<path>) su
# primera entrada es el gitdir, no el directorio de trabajo; este se lee de
# core.worktree (por-worktree tras la migracion, o compartido antes).
repo_main_checkout() {
  local dir="$1" common cw
  common="$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
    || return 1
  cw="$(git config -f "$common/config.worktree" --get core.worktree 2>/dev/null \
    || git config -f "$common/config" --get core.worktree 2>/dev/null || true)"
  if [[ -n "$cw" ]]; then
    (cd "$common" && cd "$cw" && pwd -P)
  elif [[ "$(basename "$common")" == ".git" ]]; then
    canon "$(dirname "$common")"
  else
    return 1
  fi
}

# Deja en WT_PATH la raiz del worktree que contiene <dir> y en REPO_ROOT la
# del checkout principal (ambas en forma fisica).
wt_resolve_paths() {
  local dir="$1"
  [[ -d "$dir" ]] || fail "No existe el directorio '$dir'."
  WT_PATH="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" \
    || fail "'$dir' no es un worktree de git."
  WT_PATH="$(canon "$WT_PATH")"
  REPO_ROOT="$(repo_main_checkout "$WT_PATH")" \
    || fail "No se pudo resolver el checkout principal de '$WT_PATH'."
}

# Superproyecto de mas arriba del checkout principal (el mismo repo si no es
# un submodulo).
top_superproject() {
  local dir="$REPO_ROOT" parent
  while parent="$(git -C "$dir" rev-parse --show-superproject-working-tree 2>/dev/null)" \
    && [[ -n "$parent" ]]; do
    dir="$parent"
  done
  canon "$dir"
}

# Contenedor de los worktrees: <padre>/<superproyecto>-worktrees, compartido
# por el superproyecto y los submodulos (WT_BASE_DIR lo sobrescribe).
wt_base_dir() {
  if [[ -n "${WT_BASE_DIR:-}" ]]; then
    printf '%s' "$WT_BASE_DIR"
  else
    local top
    top="$(top_superproject)"
    printf '%s/%s-worktrees' "$(dirname "$top")" "$(basename "$top")"
  fi
}

wt_dir_for() {
  printf '%s/%s-%s' "$(wt_base_dir)" "$WT_SCOPE" "$1"
}

# --- Submodulos ---------------------------------------------------------------

# Migra core.worktree de la config compartida de un repo a config por-worktree
# (extensions.worktreeConfig). En un submodulo absorbido, core.worktree vive en
# la config compartida: un worktree nuevo lo heredaria y operaria sobre el
# checkout principal, y "git submodule update" dentro de un worktree anidado lo
# reescribiria y romperia el checkout principal. Sin core.worktree compartido
# (.git embebido) no hay nada que migrar. Idempotente.
migrate_worktree_config() {
  local repo="$1" common shared
  common="$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
    || fail "No se pudo resolver el gitdir de '$repo'."
  shared="$(git config -f "$common/config" --get core.worktree 2>/dev/null || true)"
  [[ -n "$shared" ]] || return 0

  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "[dry-run] Migraria core.worktree compartido a config por-worktree: $repo"
    return 0
  fi
  info "Migrando core.worktree compartido a config por-worktree: $repo"
  # Primero se escribe el valor por-worktree y recien despues se quita el
  # compartido: si la escritura falla, el checkout principal conserva su
  # core.worktree y sigue resolviendo su working tree.
  git -C "$repo" config extensions.worktreeConfig true
  git -C "$repo" config --worktree core.worktree "$shared"
  git config -f "$common/config" --unset core.worktree
}

# Emite "<sha>\t<path>" por cada gitlink del worktree (de la ref base si el
# worktree todavia no existe, en un dry-run de wt-new.sh).
list_gitlinks() {
  if [[ ! -e "$WT_PATH/.git" ]]; then
    git -C "$REPO_ROOT" ls-tree -r --full-tree "${REUSE_BRANCH:-$BASE_REF}" \
      | awk '$2 == "commit" { print $3"\t"$4 }'
  else
    git -C "$WT_PATH" ls-files -s | awk '$1 == "160000" { print $2"\t"$4 }'
  fi
}

# Monta cada submodulo inicializado en el checkout principal como worktree
# anidado (detached) en el commit registrado por el superproyecto.
mount_submodules() {
  [[ "$WT_MOUNT_SUBMODULES" -eq 1 ]] || return 0
  local sha path sub_main target out
  MOUNTED_SUBMODULES=()

  # Los gitlinks llegan por el fd 3: ningun hijo del bucle puede consumirlos
  # leyendo el stdin.
  while IFS=$'\t' read -r -u 3 sha path; do
    [[ -n "$path" ]] || continue
    sub_main="$REPO_ROOT/$path"
    if [[ ! -e "$sub_main/.git" ]]; then
      warn "submodulo '$path' no esta inicializado en el checkout principal; se omite."
      continue
    fi
    if [[ -e "$WT_PATH/$path/.git" ]]; then
      info "Submodulo ya montado, se omite: $path"
      continue
    fi

    migrate_worktree_config "$sub_main"
    if [[ "$DRY_RUN" -eq 1 ]]; then
      info "[dry-run] git -C $sub_main worktree add --detach $WT_PATH/$path $sha"
      MOUNTED_SUBMODULES+=("$path")
      continue
    fi

    target="$sha"
    if ! git -C "$sub_main" cat-file -e "${sha}^{commit}" 2>/dev/null; then
      info "Commit $sha de '$path' no esta localmente; intentando 'git fetch origin'..."
      git -C "$sub_main" fetch --quiet origin 2>/dev/null </dev/null || true
      if ! git -C "$sub_main" cat-file -e "${sha}^{commit}" 2>/dev/null; then
        target="$(git -C "$sub_main" rev-parse HEAD)"
        warn "no se encontro el commit $sha de '$path'; se monta en el HEAD del submodulo ($target)."
      fi
    fi

    # "git worktree add" del superproyecto deja el directorio vacio.
    if [[ -d "$WT_PATH/$path" && -z "$(ls -A "$WT_PATH/$path" 2>/dev/null)" ]]; then
      rmdir "$WT_PATH/$path"
    fi
    mkdir -p "$(dirname "$WT_PATH/$path")"
    out="$(git -C "$sub_main" worktree add --detach "$WT_PATH/$path" "$target" 2>&1 </dev/null)" \
      || fail "No se pudo montar el submodulo '$path':
$out"
    MOUNTED_SUBMODULES+=("$path")
  done 3< <(list_gitlinks)

  if [[ ${#MOUNTED_SUBMODULES[@]} -gt 0 ]]; then
    info "Submodulos montados como worktrees anidados: ${MOUNTED_SUBMODULES[*]}"
  fi
}

# Script de setup de un submodulo montado: el de su worktree anidado si existe
# (version de esa rama), si no el de su checkout principal.
submodule_setup_script() {
  local path="$1"
  if [[ -f "$WT_PATH/$path/$WT_SUBMODULE_SETUP" ]]; then
    printf '%s' "$WT_PATH/$path/$WT_SUBMODULE_SETUP"
  elif [[ -f "$REPO_ROOT/$path/$WT_SUBMODULE_SETUP" ]]; then
    printf '%s' "$REPO_ROOT/$path/$WT_SUBMODULE_SETUP"
  fi
}

# Prepara cada submodulo montado con su propio wt-setup.sh, pasandole los
# puertos del superproyecto para que backend y frontend se encuentren.
delegate_submodule_setups() {
  [[ "$WT_MOUNT_SUBMODULES" -eq 1 ]] || return 0
  local sha path script args
  while IFS=$'\t' read -r -u 3 sha path; do
    [[ -n "$path" ]] || continue
    [[ -e "$REPO_ROOT/$path/.git" ]] || continue
    script="$(submodule_setup_script "$path")"
    if [[ -z "$script" ]]; then
      warn "submodulo '$path' sin $WT_SUBMODULE_SETUP; no se prepara."
      continue
    fi
    # El host sale del .wt-env copiado; --name solo se reenvia si se paso.
    args=()
    [[ "${NAME_EXPLICIT:-0}" -eq 1 ]] && args+=(--name "$NAME")
    if [[ -f "$WT_PATH/$WT_ENV_FILE" || "$DRY_RUN" -eq 1 ]]; then
      args+=(--ports-from "$WT_PATH/$WT_ENV_FILE")
    fi
    if [[ "$DRY_RUN" -eq 1 && ! -e "$WT_PATH/$path/.git" ]]; then
      info "[dry-run] bash $script ${args[*]:-} $WT_PATH/$path"
      continue
    fi
    [[ "$DRY_RUN" -eq 1 ]] && args+=(--dry-run)
    info "Preparando submodulo '$path' con su setup..."
    bash "$script" ${args[@]+"${args[@]}"} "$WT_PATH/$path" </dev/null \
      || fail "Fallo el setup del submodulo '$path'."
  done 3< <(list_gitlinks)
}

# --- Recursos del worktree ----------------------------------------------------

# Emite los archivos locales del checkout principal que matchean WT_LOCAL_FILES.
expand_local_files() {
  (
    cd "$REPO_ROOT" || exit 1
    shopt -s nullglob
    local pattern f
    for pattern in ${WT_LOCAL_FILES[@]+"${WT_LOCAL_FILES[@]}"}; do
      # shellcheck disable=SC2086 # expansion de glob intencional
      for f in $pattern; do
        [[ -f "$f" ]] && printf '%s\n' "$f"
      done
    done
  )
}

copy_local_files() {
  [[ ${#WT_LOCAL_FILES[@]} -gt 0 ]] || return 0
  local f copied=()
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    # No pisa un archivo existente (re-ejecucion o archivo versionado).
    [[ -e "$WT_PATH/$f" ]] && continue
    run_cmd mkdir -p "$(dirname "$WT_PATH/$f")"
    run_cmd cp -p "$REPO_ROOT/$f" "$WT_PATH/$f"
    copied+=("$f")
  done < <(expand_local_files)
  if [[ ${#copied[@]} -gt 0 ]]; then
    info "Archivos locales copiados del checkout principal (sin leerlos): ${copied[*]}"
  else
    info "No hay archivos locales nuevos para copiar."
  fi
}

clone_dirs() {
  local rel src dst
  for rel in ${WT_CLONE_DIRS[@]+"${WT_CLONE_DIRS[@]}"}; do
    src="$REPO_ROOT/$rel"
    dst="$WT_PATH/$rel"
    [[ -d "$src" && ! -e "$dst" ]] || continue
    info "Clonando '$rel' (APFS clonefile)..."
    if [[ "$DRY_RUN" -eq 1 ]]; then
      info "[dry-run] cp -Rc '$src' '$dst'"
      continue
    fi
    mkdir -p "$(dirname "$dst")"
    if ! cp -Rc "$src" "$dst" 2>/dev/null; then
      warn "cp -Rc fallo para '$rel'; usando cp -R (mas lento)."
      rm -rf "$dst"
      cp -R "$src" "$dst"
    fi
  done
}

link_siblings() {
  local name src dst
  for name in ${WT_SIBLING_LINKS[@]+"${WT_SIBLING_LINKS[@]}"}; do
    src="$(dirname "$REPO_ROOT")/$name"
    dst="$(dirname "$WT_PATH")/$name"
    if [[ -e "$dst" || -L "$dst" ]]; then
      info "Hermano '../$name' ya presente junto al worktree, se conserva."
      continue
    fi
    if [[ ! -d "$src" ]]; then
      warn "no existe '$src'; el worktree no tendra '../$name'."
      continue
    fi
    run_cmd ln -s "$src" "$dst"
    info "Hermano '../$name' enlazado al del checkout principal: $dst -> $src"
  done
}

install_deps() {
  local check lock cmd dir argv marker sum gitdir
  for check in ${WT_DEP_CHECKS[@]+"${WT_DEP_CHECKS[@]}"}; do
    IFS='|' read -r lock cmd dir <<<"$check"
    [[ -f "$WT_PATH/$lock" ]] || continue
    # Marcador en el gitdir del worktree (fuera del working tree): recuerda el
    # lockfile ya instalado para no repetir la instalacion en cada setup. Si el
    # gitdir no se resuelve, no hay marcador (nunca se escribe fuera de el).
    gitdir="$(git -C "$WT_PATH" rev-parse --path-format=absolute --git-dir 2>/dev/null || true)"
    marker=""
    [[ -n "$gitdir" && -d "$gitdir" ]] && marker="$gitdir/wt-deps-${lock//[^A-Za-z0-9]/_}"
    sum="$(cksum <"$WT_PATH/$lock")"
    if [[ -e "$WT_PATH/$dir" ]]; then
      cmp -s "$REPO_ROOT/$lock" "$WT_PATH/$lock" && continue
      [[ -n "$marker" && "$(cat "$marker" 2>/dev/null)" == "$sum" ]] && continue
    fi
    read -r -a argv <<<"$cmd"
    if [[ "$DRY_RUN" -eq 1 ]]; then
      info "[dry-run] (cd $WT_PATH && $cmd)  # '$lock' difiere o falta '$dir'"
      continue
    fi
    info "'$lock' difiere del checkout principal o falta '$dir'. Ejecutando: $cmd"
    (cd "$WT_PATH" && "${argv[@]}") || fail "Fallo '$cmd' en $WT_PATH."
    [[ -z "$marker" ]] || printf '%s\n' "$sum" >"$marker"
  done
}

# --- Puertos y hostname (.wt-env) ---------------------------------------------

# Host del worktree: wt-<nombre>.localhost. Cookies y localStorage son por
# origen; el host propio evita mezclar sesiones entre worktrees.
wt_hostname() {
  local h
  h="$(printf '%s' "$NAME" | tr '[:upper:]' '[:lower:]')"
  h="${h//_/-}"
  printf 'wt-%s.localhost' "$h"
}

# Emite el WT_SLOT de cada worktree de este repo y alcance que ya tiene .wt-env.
used_slots() {
  local line path env
  while IFS= read -r line; do
    [[ "$line" == "worktree "* ]] || continue
    path="${line#worktree }"
    env="$path/$WT_ENV_FILE"
    [[ -f "$env" && "$(wt_env_value "$env" WT_SCOPE)" == "$WT_SCOPE" ]] || continue
    wt_env_value "$env" WT_SLOT
  done < <(git -C "$REPO_ROOT" worktree list --porcelain)
}

acquire_ports_lock() {
  local lock="$1" i
  for ((i = 0; i < 100; i++)); do
    if mkdir "$lock" 2>/dev/null; then
      WT_PORTS_LOCK_HELD="$lock"
      return 0
    fi
    if [[ -n "$(find "$lock" -maxdepth 0 -mmin +"$WT_PORTS_LOCK_STALE_MINUTES" 2>/dev/null)" ]]; then
      warn "se descarta un lock de puertos abandonado: $lock"
      rmdir "$lock" 2>/dev/null || true
      continue
    fi
    sleep 0.1
  done
  fail "No se pudo tomar el lock de puertos ($lock). Si ningun setup esta corriendo: rmdir '$lock'"
}

release_ports_lock() {
  if [[ -n "$WT_PORTS_LOCK_HELD" ]]; then
    rmdir "$WT_PORTS_LOCK_HELD" 2>/dev/null || true
    WT_PORTS_LOCK_HELD=""
  fi
}

# Excluye .wt-env en info/exclude (compartido por los worktrees del repo), para
# que no figure como archivo sin seguimiento ni impida "git worktree remove".
exclude_wt_env() {
  local exclude
  exclude="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)/info/exclude"
  mkdir -p "$(dirname "$exclude")"
  grep -qxF "/$WT_ENV_FILE" "$exclude" 2>/dev/null || printf '/%s\n' "$WT_ENV_FILE" >>"$exclude"
}

# Escribe $WT_PATH/.wt-env: copia el de --ports-from (worktree anidado del
# superproyecto) o asigna el primer slot libre segun WT_PORT_SPECS. Si ya
# existe, lo conserva.
allocate_ports() {
  local env_file="$WT_PATH/$WT_ENV_FILE"
  [[ -n "${PORTS_FROM:-}" || ${#WT_PORT_SPECS[@]} -gt 0 ]] || return 0
  [[ "$DRY_RUN" -eq 1 ]] || exclude_wt_env

  if [[ -f "$env_file" ]]; then
    if [[ -n "${PORTS_FROM:-}" && -f "$PORTS_FROM" ]] && ! cmp -s "$PORTS_FROM" "$env_file"; then
      # --ports-from gana sobre un .wt-env previo: el superproyecto manda.
      if [[ "$DRY_RUN" -eq 1 ]]; then
        info "[dry-run] cp $PORTS_FROM $env_file (reemplaza los puertos previos)"
      else
        cp "$PORTS_FROM" "$env_file"
        info "Puertos actualizados desde $PORTS_FROM (--ports-from)."
      fi
    else
      info "Puertos ya asignados ($WT_ENV_FILE existente), se conservan."
    fi
    # --name explicito (wt-setup.sh) cambia el host aunque los puertos se conserven.
    local host
    host="$(wt_hostname)"
    if [[ "${NAME_EXPLICIT:-0}" -eq 1 && "$(wt_env_value "$env_file" WT_HOST)" != "$host" ]]; then
      if [[ "$DRY_RUN" -eq 1 ]]; then
        info "[dry-run] Cambiaria WT_HOST a $host en $env_file"
      else
        sed -i.bak "s/^WT_HOST=.*/WT_HOST=$host/" "$env_file" && rm -f "$env_file.bak"
        info "Host actualizado por --name: $host"
      fi
    fi
  elif [[ -n "${PORTS_FROM:-}" ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
      info "[dry-run] cp $PORTS_FROM $env_file"
      return 0
    fi
    [[ -f "$PORTS_FROM" ]] || fail "No existe el archivo de puertos '$PORTS_FROM' (--ports-from)."
    cp "$PORTS_FROM" "$env_file"
    info "Puertos tomados de $PORTS_FROM."
  else
    if [[ "$DRY_RUN" -eq 1 ]]; then
      info "[dry-run] Asignaria un bloque de puertos libre y host $(wt_hostname) en $env_file"
      return 0
    fi
    local lock used slot spec key base port busy found=0 lines
    lock="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)/$WT_PORTS_LOCK_NAME"
    acquire_ports_lock "$lock"
    used="$(used_slots)"
    for ((slot = 1; slot <= WT_MAX_SLOTS; slot++)); do
      grep -qx "$slot" <<<"$used" && continue
      busy=0
      lines=""
      for spec in ${WT_PORT_SPECS[@]+"${WT_PORT_SPECS[@]}"}; do
        key="${spec%%:*}"
        base="${spec#*:}"
        port=$((base + slot * WT_PORT_STEP))
        if port_in_use "$port"; then
          busy=1
          break
        fi
        lines+="$key=$port"$'\n'
      done
      if [[ "$busy" -eq 0 ]]; then
        found=1
        break
      fi
    done
    if [[ "$found" -ne 1 ]]; then
      release_ports_lock
      fail "No hay bloques de puertos libres (se probaron $WT_MAX_SLOTS)."
    fi
    # Se escribe con el lock tomado: el proximo setup ya ve este slot en uso.
    {
      echo "# Generado por scripts/wt-setup.sh: puertos y host de este worktree."
      echo "# Lo lee scripts/wt-serve.sh. Borralo y re-ejecuta wt-setup.sh para reasignarlos."
      echo "WT_SCOPE=$WT_SCOPE"
      echo "WT_SLOT=$slot"
      echo "WT_HOST=$(wt_hostname)"
      printf '%s' "$lines"
    } >"$env_file"
    release_ports_lock
  fi

  local k summary=""
  for k in $(sed -n 's/^\([A-Z_]*_PORT\)=.*/\1/p' "$env_file"); do
    summary+=" $k=$(wt_env_value "$env_file" "$k")"
  done
  info "Host: $(wt_env_value "$env_file" WT_HOST). Puertos:$summary"
}

# --- Preparacion completa -----------------------------------------------------

# Pasos comunes de wt-new.sh y wt-setup.sh, en orden: los puertos antes de
# delegar, porque los submodulos los copian con --ports-from.
wt_prepare() {
  mount_submodules
  copy_local_files
  clone_dirs
  link_siblings
  allocate_ports
  install_deps
  delegate_submodule_setups
}

print_ready_summary() {
  local env_file="$WT_PATH/$WT_ENV_FILE"
  echo "=================================================="
  echo "Worktree listo: $WT_PATH"
  echo "  Checkout principal: $REPO_ROOT"
  if [[ ${#MOUNTED_SUBMODULES[@]} -gt 0 ]]; then
    echo "  Submodulos montados (detached; para crear rama:"
    echo "  git -C $WT_PATH/<submodulo> switch -c <rama>): ${MOUNTED_SUBMODULES[*]}"
  fi
  if [[ -f "$env_file" ]]; then
    echo "  Host y puertos en $WT_ENV_FILE; servidores: bash scripts/wt-serve.sh"
  fi
  local note
  for note in ${WT_SUMMARY_NOTES[@]+"${WT_SUMMARY_NOTES[@]}"}; do
    echo "  $note"
  done
  echo "  Para eliminarlo: bash scripts/wt-rm.sh $WT_PATH"
  echo "=================================================="
}
