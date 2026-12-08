#!/usr/bin/env bash
# ==============================================================================
# Pipeline de Despliegue Automatizado Hardened - Unidad 3 (Docker Compose + TLS)
# SLEP Los Libertadores - Sistema de Gestión Patrimonial e Inventario
# ==============================================================================
set -euo pipefail

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1"; }

# ------------------------------------------------------------------------------
# 1. Determinar directorio del proyecto
# ------------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

if [ -d "/var/www/slep-app" ] && [ "$PROJECT_DIR" != "/var/www/slep-app" ]; then
    log_info "Directorio de producción detectado en /var/www/slep-app."
    PROJECT_DIR="/var/www/slep-app"
fi

cd "$PROJECT_DIR"
log_info "Directorio de trabajo: $PROJECT_DIR"

TARGET_BRANCH="${1:-main}"

# ------------------------------------------------------------------------------
# 2. Verificación de dependencias (Git, Docker, Docker Compose, OpenSSL)
# ------------------------------------------------------------------------------
log_info "Verificando herramientas del sistema..."

for bin in git docker openssl curl; do
    if ! command -v "$bin" &>/dev/null; then
        log_error "Herramienta requerida no instalada: $bin"
        exit 1
    fi
done

if docker compose version &>/dev/null; then
    COMPOSE="docker compose"
elif command -v docker-compose &>/dev/null; then
    COMPOSE="docker-compose"
else
    log_error "No se encontró Docker Compose."
    exit 1
fi

log_success "Dependencias verificadas ($($COMPOSE version))"

# ------------------------------------------------------------------------------
# 3. Liberar puertos 80/443 si Nginx nativo está activo en la VM (Herencia de U1)
# ------------------------------------------------------------------------------
if command -v systemctl &>/dev/null; then
    if systemctl is-active --quiet nginx; then
        log_warn "Nginx nativo del host está activo. Deteniéndolo para liberar puertos 80/443..."
        sudo systemctl stop nginx || true
        sudo systemctl disable nginx || true
        log_success "Nginx nativo detenido."
    fi
fi

# ------------------------------------------------------------------------------
# 4. Actualización del código fuente desde GitHub
# ------------------------------------------------------------------------------
log_info "Actualizando código desde origin/$TARGET_BRANCH..."
git fetch origin "$TARGET_BRANCH"

CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [ "$CURRENT_BRANCH" != "$TARGET_BRANCH" ]; then
    log_info "Cambiando de rama '$CURRENT_BRANCH' a '$TARGET_BRANCH'..."
    git checkout "$TARGET_BRANCH"
fi

git pull origin "$TARGET_BRANCH"
COMMIT_HASH="$(git rev-parse --short HEAD)"
log_success "Código actualizado al commit $COMMIT_HASH."

# ------------------------------------------------------------------------------
# 5. Gestión segura de secretos (.env no versionado con permisos 600)
# ------------------------------------------------------------------------------
if [ ! -f .env ]; then
    log_warn "Archivo .env no encontrado. Generando .env con credenciales criptográficas aleatorias..."
    cp .env.example .env

    GEN_APP_KEY="base64:$(openssl rand -base64 32)"
    GEN_DB_PASS="$(openssl rand -hex 20)"
    GEN_ROOT_PASS="$(openssl rand -hex 24)"
    GEN_BACKUP_PASS="$(openssl rand -hex 24)"

    sed -i "s|^APP_KEY=.*|APP_KEY=${GEN_APP_KEY}|" .env
    sed -i "s|^DB_PASSWORD=.*|DB_PASSWORD=${GEN_DB_PASS}|" .env
    sed -i "s|^MYSQL_ROOT_PASSWORD=.*|MYSQL_ROOT_PASSWORD=${GEN_ROOT_PASS}|" .env
    sed -i "s|^BACKUP_ENCRYPTION_PASSPHRASE=.*|BACKUP_ENCRYPTION_PASSPHRASE=${GEN_BACKUP_PASS}|" .env

    chmod 600 .env
    log_success "Archivo .env creado con secretos aleatorios y permisos restringidos (600)."
else
    chmod 600 .env || true
    if grep -q "CHANGE_ME_" .env; then
        log_error "El archivo .env contiene valores placeholder 'CHANGE_ME_'. Reemplácelos antes de desplegar."
        exit 1
    fi
fi

set -a
# shellcheck disable=SC1091
source .env
set +a

# ------------------------------------------------------------------------------
# 6. Verificación de certificados TLS para HTTPS (:443)
# ------------------------------------------------------------------------------
CERTS_DIR="$PROJECT_DIR/infrastructure/proxy/certs"
WEBROOT_DIR="$PROJECT_DIR/infrastructure/proxy/certbot-webroot"
mkdir -p "$CERTS_DIR" "$WEBROOT_DIR"

if [ ! -f "$CERTS_DIR/fullchain.pem" ] || [ ! -f "$CERTS_DIR/privkey.pem" ]; then
    log_warn "Certificados TLS no encontrados en $CERTS_DIR. Generando certificado OpenSSL inicial..."
    DETECTED_IP="$(curl -s --max-time 3 http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || echo 'localhost')"
    bash "$PROJECT_DIR/scripts/security/setup_tls.sh" --mode openssl --cn "$DETECTED_IP"
    log_success "Certificado TLS generado para CN=${DETECTED_IP}. (Puede cambiar a Let's Encrypt con setup_tls.sh --mode letsencrypt)."
else
    log_success "Certificados TLS encontrados en $CERTS_DIR."
fi

# ------------------------------------------------------------------------------
# 7. Construcción y orquestación con Docker Compose (3 redes segmentadas)
# ------------------------------------------------------------------------------
log_info "Construyendo imágenes endurecidas (Gateway, Frontend y 3 Microservicios Backend)..."
$COMPOSE build --pull

log_info "Levantando clúster endurecido de 8 servicios en 3 zonas de red (public/internal/data)..."
$COMPOSE up -d --remove-orphans

# ------------------------------------------------------------------------------
# 8. Modelo de Inteligencia Artificial (Ollama aislado en red slep-data)
# ------------------------------------------------------------------------------
OLLAMA_MODEL="${OLLAMA_MODEL:-qwen2.5:1.5b}"
log_info "Verificando disponibilidad del modelo de IA ($OLLAMA_MODEL)..."

max_wait=30
count=0
until $COMPOSE exec -T ollama ollama list >/dev/null 2>&1 || [ "$count" -ge "$max_wait" ]; do
    count=$((count + 1))
    sleep 1
done

if $COMPOSE exec -T ollama ollama list 2>/dev/null | grep -q "$OLLAMA_MODEL"; then
    log_success "Modelo de IA '$OLLAMA_MODEL' ya se encuentra en el volumen persistente."
else
    log_info "Conectando temporalmente slep-ollama para descargar '$OLLAMA_MODEL' (primera vez)..."
    docker network connect bridge slep-ollama || true
    $COMPOSE exec -T ollama ollama pull "$OLLAMA_MODEL"
    docker network disconnect bridge slep-ollama || true
    log_success "Modelo '$OLLAMA_MODEL' descargado y aislamiento de red slep-data restaurado."
fi

# ------------------------------------------------------------------------------
# 9. Verificación de Salud HTTPS y Redirección HTTP->HTTPS
# ------------------------------------------------------------------------------
log_info "Verificando redirección HTTP->HTTPS y salud de la API..."
sleep 5

GATEWAY_HTTP_PORT="${GATEWAY_HTTP_PORT:-80}"
GATEWAY_HTTPS_PORT="${GATEWAY_HTTPS_PORT:-443}"
HEALTH_URL="https://127.0.0.1:${GATEWAY_HTTPS_PORT}/api/health"
GATEWAY_URL="http://127.0.0.1:${GATEWAY_HTTP_PORT}/healthz"

max_retries=20
retry=0
healthy=false

while [ "$retry" -lt "$max_retries" ]; do
    retry=$((retry + 1))
    if curl -s -f "$GATEWAY_URL" >/dev/null 2>&1 && curl -sk -f "$HEALTH_URL" >/dev/null 2>&1; then
        healthy=true
        break
    fi
    log_info "Esperando respuesta saludable de HTTPS /api/health ($retry/$max_retries)..."
    sleep 3
done

HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${GATEWAY_HTTP_PORT}/" || echo '000')"

echo ""
echo "=============================================================================="
if [ "$healthy" = true ]; then
    log_success "¡Despliegue endurecido completado! HTTPS operativo (Redirección HTTP: $HTTP_CODE)."
else
    log_warn "El despliegue finalizó, pero algunos servicios aún están inicializando."
fi
echo "=============================================================================="
echo ""

log_info "Estado actual del clúster de contenedores:"
$COMPOSE ps

echo ""
log_info "Endpoints disponibles (Cifrados con HTTPS/TLS 1.2+):"
echo " - Aplicación Web (Frontend) : https://localhost:${GATEWAY_HTTPS_PORT}/"
echo " - Monitoreo de Salud API    : https://localhost:${GATEWAY_HTTPS_PORT}/api/health"
echo " - Estado Asistente IA       : https://localhost:${GATEWAY_HTTPS_PORT}/api/ia/estado"
echo " - Panel Monitoreo Portainer : https://localhost:${GATEWAY_HTTPS_PORT}/portainer/ (puerto 9000 cerrado en host)"
echo ""
