#!/usr/bin/env bash
# ============================================================================
# HSA Fornecedores - script de ATUALIZACAO em producao (Linux/Docker)
#
# Uso normal (feito UMA vez a copia deste arquivo para a raiz do projeto
# no servidor; a cada atualizacao basta copiar o zip novo e rodar):
#   ./atualizar.sh [pacote.zip]        (padrao: ./hsa-atualizacao.zip)
#
# Rollback (volta codigo + banco do backup feito pelo script):
#   ./atualizar.sh --rollback <pasta_backup-deploy-AAAAMMDD_HHMMSS>
#
# Variaveis uteis:
#   SERVICE=<nome>       servico do docker compose (auto se houver 1 so)
#   CONTAINER_NAME=<nome> container avulso (sem compose)
#
# O que ele faz: valida o pacote -> backup (codigo+banco+uploads) ->
# para o servico -> copia SOMENTE codigo -> sobe (build se necessario) ->
# verifica se a pagina responde. NUNCA copia hsa_fornecedores.db/uploads
# do pacote e NUNCA usa "down -v" / volume rm.
# ============================================================================
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$APP_DIR"
STAMP="$(date +%Y%m%d_%H%M%S)"
COMPOSE_CMD=""
SERVICE="${SERVICE:-}"
CONTAINER=""
CONTAINER_NAME="${CONTAINER_NAME:-}"
WORKDIR="/app"
BIND_CODE=0
CAPTURED_ARGS=""
CAPTURED_CMD=""

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERRO: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
def_detect_stack() {
    COMPOSE_CMD=""
    if [ -f docker-compose.yml ] || [ -f docker-compose.yaml ] || [ -f compose.yml ] || [ -f compose.yaml ]; then
        if docker compose version >/dev/null 2>&1; then
            COMPOSE_CMD="docker compose"
        elif command -v docker-compose >/dev/null 2>&1; then
            COMPOSE_CMD="docker-compose"
        else
            die "Existe arquivo compose, mas 'docker compose'/'docker-compose' nao foi encontrado."
        fi
        if [ -z "$SERVICE" ]; then
            local svcs=()
            mapfile -t svcs < <($COMPOSE_CMD config --services 2>/dev/null || true)
            if [ "${#svcs[@]}" -eq 1 ]; then
                SERVICE="${svcs[0]}"
            else
                for s in "${svcs[@]}"; do [ "$s" = "app" ] && SERVICE="app"; done
            fi
            [ -n "$SERVICE" ] || die "Compose com varios servicos. Rode: SERVICE=<nome> $0 ..."
        fi
        CONTAINER="$($COMPOSE_CMD ps -q "$SERVICE" 2>/dev/null || true)"
        [ -n "$CONTAINER" ] || die "Container do servico '$SERVICE' nao encontrado. Confira com: $COMPOSE_CMD ps -a"
    else
        if [ -z "$CONTAINER_NAME" ]; then
            CONTAINER_NAME="$(docker ps -a --format '{{.Names}} {{.Image}}' 2>/dev/null | grep -i hsa | head -1 | awk '{print $1}' || true)"
        fi
        [ -n "$CONTAINER_NAME" ] || die "Sem compose e sem container HSA detectado. Defina CONTAINER_NAME=<nome>."
        CONTAINER="$CONTAINER_NAME"
        docker inspect "$CONTAINER" >/dev/null 2>&1 || die "Container '$CONTAINER' nao existe."
    fi

    WORKDIR="$(docker inspect -f '{{.Config.WorkingDir}}' "$CONTAINER" 2>/dev/null || true)"
    [ -n "$WORKDIR" ] || WORKDIR="/app"

    BIND_CODE=0
    local pair src dst
    for pair in $(docker inspect -f '{{range .Mounts}}{{.Source}}|{{.Destination}} {{end}}' "$CONTAINER" 2>/dev/null || true); do
        src="${pair%%|*}"; dst="${pair##*|}"
        if [ "$src" = "$APP_DIR" ] && [ "$dst" = "$WORKDIR" ]; then
            BIND_CODE=1
        fi
    done
}

# Guarda os argumentos do "docker run" atual (para recriar o container avulso
# com as mesmas montagens/portas/env). Precisa de python3 no host.
def_capture_run_args() {
    command -v python3 >/dev/null 2>&1 || die "Modo 'docker run' sem bind mount exige python3 no servidor (sudo apt-get install -y python3) ou adote docker-compose.yml."
    local tmpjson
    tmpjson="$(mktemp)"
    docker inspect "$CONTAINER" > "$tmpjson"
    CAPTURED_ARGS="$(python3 - "$tmpjson" <<'PYEOF'
import json, shlex, sys
d = json.load(open(sys.argv[1]))[0]
args = []
hc = d.get("HostConfig") or {}
restart = (hc.get("RestartPolicy") or {}).get("Name", "")
if restart and restart != "no":
    args += ["--restart", restart]
net = hc.get("NetworkMode", "")
if net and net != "default":
    args += ["--network", net]
for m in d.get("Mounts") or []:
    spec = "%s:%s" % (m.get("Source", ""), m.get("Destination", ""))
    if not m.get("RW", True):
        spec += ":ro"
    args += ["-v", spec]
for cport, bindings in (((d.get("NetworkSettings") or {}).get("Ports") or {}).items()):
    if not bindings:
        continue
    num = cport.split("/")[0]
    for b in bindings:
        hi, hp = b.get("HostIp", ""), b.get("HostPort", "")
        args += ["-p", ("%s:%s:%s" % (hi, hp, num) if hi else "%s:%s" % (hp, num))]
cfg = d.get("Config") or {}
for e in cfg.get("Env") or []:
    args += ["-e", e]
if cfg.get("User"):
    args += ["-u", cfg["User"]]
cmd = (cfg.get("Entrypoint") or []) + (cfg.get("Cmd") or [])
print(shlex.join(args))
PYEOF
)" || die "Falha ao ler a configuracao atual do container (nada foi parado)."
    CAPTURED_CMD="$(python3 - "$tmpjson" <<'PYEOF2'
import json, shlex, sys
d = json.load(open(sys.argv[1]))[0]
cfg = d.get("Config") or {}
cmd = (cfg.get("Entrypoint") or []) + (cfg.get("Cmd") or [])
print(shlex.join(cmd))
PYEOF2
)" || CAPTURED_CMD=""
    rm -f "$tmpjson"
}

def_stop() {
    say "Parando o servico..."
    if [ -n "$COMPOSE_CMD" ]; then
        $COMPOSE_CMD stop "$SERVICE" >/dev/null 2>&1 || true
    else
        docker stop "$CONTAINER" >/dev/null 2>&1 || true
    fi
}

def_start() {
    say "Subindo a aplicacao atualizada..."
    if [ "$BIND_CODE" = "1" ]; then
        say "Codigo e bind mount da pasta do projeto: nao precisa rebuild."
        if [ -n "$COMPOSE_CMD" ]; then
            $COMPOSE_CMD up -d "$SERVICE"
            CONTAINER="$($COMPOSE_CMD ps -q "$SERVICE" || true)"
        else
            docker start "$CONTAINER" >/dev/null
        fi
    elif [ -n "$COMPOSE_CMD" ]; then
        $COMPOSE_CMD up -d --build "$SERVICE"
        CONTAINER="$($COMPOSE_CMD ps -q "$SERVICE" || true)"
    else
        local img="hsa-fornecedores-atualizada:$STAMP"
        say "Recriando a imagem Docker (pode demorar)..."
        docker build -t "$img" "$APP_DIR"
        docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
        say "Recriando o container com as mesmas montagens/portas..."
        # shellcheck disable=SC2086
        eval "docker run -d --name $(printf %q "$CONTAINER") $CAPTURED_ARGS $(printf %q "$img") $CAPTURED_CMD"
    fi
}

def_backup_data() {
    local dest="$1"
    mkdir -p "$dest/uploads"
    local ok=0 suf
    for suf in "" "-wal" "-shm"; do
        if docker cp "$CONTAINER:$WORKDIR/hsa_fornecedores.db$suf" "$dest/hsa_fornecedores.db$suf" 2>/dev/null; then
            ok=1
        elif [ -f "$APP_DIR/hsa_fornecedores.db$suf" ]; then
            cp "$APP_DIR/hsa_fornecedores.db$suf" "$dest/"
            ok=1
        fi
    done
    [ "$ok" = "1" ] || die "Nao consegui copiar o banco de dados. Abortando (o codigo novo NAO foi aplicado)."
    docker cp "$CONTAINER:$WORKDIR/uploads/." "$dest/uploads/" 2>/dev/null \
        || cp -a "$APP_DIR/uploads/." "$dest/uploads/" 2>/dev/null || true
}

def_restore_data() {
    local src="$1" suf
    for suf in "" "-wal" "-shm"; do
        if [ -f "$src/hsa_fornecedores.db$suf" ]; then
            docker cp "$src/hsa_fornecedores.db$suf" "$CONTAINER:$WORKDIR/" 2>/dev/null \
                || cp "$src/hsa_fornecedores.db$suf" "$APP_DIR/"
        fi
    done
    if [ -d "$src/uploads" ]; then
        docker cp "$src/uploads/." "$CONTAINER:$WORKDIR/uploads/" 2>/dev/null \
            || cp -a "$src/uploads/." "$APP_DIR/uploads/" 2>/dev/null || true
    fi
}

def_verify() {
    say "Verificando se a aplicacao respondeu..."
    local i
    for i in $(seq 1 15); do
        if docker exec "$CONTAINER" python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8800/', timeout=5)" >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    return 1
}

def_show_logs_hint() {
    if [ -n "$COMPOSE_CMD" ]; then
        $COMPOSE_CMD logs --tail=50 "$SERVICE"
    else
        docker logs --tail=50 "$CONTAINER"
    fi
}

# ---------------------------------------------------------------------------
def_rollback() {
    local dir="${1:-}"
    [ -n "$dir" ] && [ -f "$dir/codigo.tar.gz" ] || die "Uso: $0 --rollback <pasta_backup-deploy-...>"
    def_detect_stack
    if [ -z "$COMPOSE_CMD" ] && [ "$BIND_CODE" != "1" ]; then
        def_capture_run_args
    fi
    say "ROLLBACK a partir de $dir"
    def_stop
    say "Restaurando codigo..."
    tar xzf "$dir/codigo.tar.gz" -C "$APP_DIR"
    say "Restaurando banco e uploads..."
    def_restore_data "$dir"
    def_start
    if def_verify; then
        say "Rollback concluido e aplicacao respondendo."
    else
        say "ATENCAO: rollback subiu, mas a verificacao falhou. Logs:"
        def_show_logs_hint || true
        exit 1
    fi
}

def_main() {
    if [ "${1:-}" = "--rollback" ]; then
        def_rollback "${2:-}"
        return
    fi

    local zip="${1:-$APP_DIR/hsa-atualizacao.zip}"
    [ -f "$zip" ] || die "Pacote nao encontrado: $zip
Gere no PC de teste com gerar-pacote.ps1 e copie com scp para esta pasta."
    command -v docker >/dev/null 2>&1 || die "Docker nao encontrado neste servidor."

    local stage
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' EXIT

    say "Extraindo o pacote em area temporaria..."
    if command -v unzip >/dev/null 2>&1; then
        unzip -q -o "$zip" -d "$stage"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -m zipfile -e "$zip" "$stage"
    else
        die "Instale 'unzip' (sudo apt-get install -y unzip) ou python3."
    fi
    find "$stage" -type d -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true

    # Zips gerados no Windows as vezes trazem nomes com '\' (ex.: "app\server.py").
    # Normaliza para caminhos reais antes de validar/copiar.
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$stage" <<'PYEOF'
import os, shutil, sys
root = sys.argv[1]
for dirpath, _dirs, files in os.walk(root):
    for fn in list(files):
        full = os.path.join(dirpath, fn)
        rel = os.path.relpath(full, root)
        if "\\" in rel:
            dest = os.path.join(root, *rel.replace("\\", "/").split("/"))
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            shutil.move(full, dest)
PYEOF
    fi

    [ -f "$stage/app/server.py" ] && [ -f "$stage/app/database.py" ] \
        || die "Pacote invalido: nao encontrei app/server.py e app/database.py na raiz do zip."
    [ ! -e "$stage/hsa_fornecedores.db" ] \
        || die "SEGURANCA: o pacote contem hsa_fornecedores.db (banco local). Abortando - regenere com gerar-pacote.ps1."

    if command -v python3 >/dev/null 2>&1; then
        say "Conferencia de sintaxe dos arquivos novos..."
        python3 -m py_compile "$stage/app/server.py" "$stage/app/database.py" "$stage/app/auth.py"
    fi

    def_detect_stack
    say "Container: $CONTAINER | WorkingDir: $WORKDIR | Bind mount de codigo: $BIND_CODE"
    if [ -z "$COMPOSE_CMD" ] && [ "$BIND_CODE" != "1" ]; then
        def_capture_run_args
    fi

    local backup_dir="$APP_DIR/backup-deploy-$STAMP"
    say "Backup do estado atual em: $backup_dir"
    mkdir -p "$backup_dir"
    tar czf "$backup_dir/codigo.tar.gz" app run.py 2>/dev/null || tar czf "$backup_dir/codigo.tar.gz" app

    def_stop
    def_backup_data "$backup_dir"
    say "Backup de dados concluido."

    say "Copiando o codigo novo (banco/uploads NAO sao tocados)..."
    cp -a "$stage/app/." "$APP_DIR/app/"
    [ -f "$stage/run.py" ] && cp "$stage/run.py" "$APP_DIR/run.py" || true
    if [ -d "$stage/tests" ]; then
        mkdir -p "$APP_DIR/tests"
        cp -a "$stage/tests/." "$APP_DIR/tests/"
    fi

    def_start

    if def_verify; then
        say "ATUALIZACAO CONCLUIDA com sucesso."
        echo "Backup desta atualizacao: $backup_dir"
        echo "Se algo der errado, volte com: ./atualizar.sh --rollback $backup_dir"
    else
        echo ""
        echo "ERRO: a aplicacao nao respondeu apos a atualizacao."
        echo "Logs recentes:"
        def_show_logs_hint || true
        echo ""
        echo "Para voltar ao estado anterior:"
        echo "  ./atualizar.sh --rollback $backup_dir"
        exit 1
    fi
}

def_main "$@"
