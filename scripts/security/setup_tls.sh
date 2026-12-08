#!/usr/bin/env bash
# ==============================================================================
# Script de Configuración TLS/HTTPS y Renovación Automática (Unidad 3 - Parte B)
# SLEP Los Libertadores - Sistema de Gestión Patrimonial e Inventario
# ==============================================================================
# Soporta dos modos:
#   1) Let's Encrypt + Certbot (recomendado con dominio/DuckDNS):
#      sudo ./scripts/security/setup_tls.sh --mode letsencrypt --domain slep.duckdns.org --email admin@slep.cl
#
#   2) OpenSSL autofirmado RSA 4096 con SAN (ideal si se usa solo IP pública AWS):
#      sudo ./scripts/security/setup_tls.sh --mode openssl --cn 54.91.35.84
#
# En ambos modos:
#   - Instala los certificados en ./infrastructure/proxy/certs/{fullchain.pem,privkey.pem}
#     (excluidos de Git en .gitignore para nunca versionar llaves privadas).
#   - Configura permisos mínimos legibles por el contenedor nginx-unprivileged (UID 101).
#   - Instala un cron automático (/etc/cron.d/slep-tls-renew) de renovación + reload de slep-gateway.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
CERTS_DIR="$PROJECT_DIR/infrastructure/proxy/certs"
WEBROOT_DIR="$PROJECT_DIR/infrastructure/proxy/certbot-webroot"

MODE="openssl"
DOMAIN=""
EMAIL=""
CN="localhost"
DAYS=90
RENEW_THRESHOLD_DAYS=30

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            MODE="$2"
            shift 2
            ;;
        --domain)
            DOMAIN="$2"
            shift 2
            ;;
        --email)
            EMAIL="$2"
            shift 2
            ;;
        --cn)
            CN="$2"
            shift 2
            ;;
        --days)
            DAYS="$2"
            shift 2
            ;;
        *)
            echo "Argumento desconocido: $1"
            exit 1
            ;;
    esac
done

mkdir -p "$CERTS_DIR" "$WEBROOT_DIR"

reload_gateway() {
    if command -v docker &>/dev/null && docker ps --format '{{.Names}}' | grep -q '^slep-gateway$'; then
        echo "[INFO] Recargando configuración TLS en contenedor slep-gateway..."
        docker exec slep-gateway nginx -s reload || docker restart slep-gateway
    fi
}

fix_cert_permissions() {
    # UID 101 corresponde al usuario no privilegiado 'nginx' dentro de nginx-unprivileged
    chown 101:101 "$CERTS_DIR/fullchain.pem" "$CERTS_DIR/privkey.pem" 2>/dev/null || true
    chmod 644 "$CERTS_DIR/fullchain.pem"
    chmod 640 "$CERTS_DIR/privkey.pem"
}

if [ "$MODE" = "openssl" ]; then
    echo "=============================================================================="
    echo " [U3] Generando certificado TLS (OpenSSL RSA-4096 + SAN) para: $CN"
    echo "=============================================================================="

    # Construir Subject Alternative Name (soporta IPv4 o DNS)
    if [[ "$CN" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        SAN="IP:${CN},IP:127.0.0.1,DNS:localhost"
    else
        SAN="DNS:${CN},DNS:localhost,IP:127.0.0.1"
    fi

    openssl req -x509 -nodes -newkey rsa:4096 \
        -sha256 \
        -days "$DAYS" \
        -keyout "$CERTS_DIR/privkey.pem" \
        -out "$CERTS_DIR/fullchain.pem" \
        -subj "/C=CL/ST=Region Metropolitana/L=Santiago/O=SLEP Los Libertadores/OU=TI-Patrimonio/CN=${CN}" \
        -addext "subjectAltName=${SAN}" \
        -addext "basicConstraints=critical,CA:FALSE" \
        -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
        -addext "extendedKeyUsage=serverAuth"

    fix_cert_permissions
    reload_gateway

    # Instalar mecanismo de renovación automática (cron diario que renueva si faltan <= 30 días)
    if [ "$EUID" -eq 0 ]; then
        cat << EOF > /usr/local/bin/slep-tls-renew.sh
#!/usr/bin/env bash
set -euo pipefail
CERT="${CERTS_DIR}/fullchain.pem"
THRESHOLD_SECS=$((RENEW_THRESHOLD_DAYS * 86400))
if [ ! -f "\$CERT" ] || ! openssl x509 -checkend "\$THRESHOLD_SECS" -noout -in "\$CERT" >/dev/null 2>&1; then
    echo "[\$(date -Iseconds)] Certificado próximo a expirar o ausente. Renovando con OpenSSL..."
    "${SCRIPT_DIR}/setup_tls.sh" --mode openssl --cn "${CN}" --days "${DAYS}"
else
    echo "[\$(date -Iseconds)] Certificado vigente (> ${RENEW_THRESHOLD_DAYS} días restantes). Sin cambios."
fi
EOF
        chmod 750 /usr/local/bin/slep-tls-renew.sh

        cat << 'EOF' > /etc/cron.d/slep-tls-renew
# Renovación automática de certificado TLS - SLEP Los Libertadores (Unidad 3)
0 3 * * * root /usr/local/bin/slep-tls-renew.sh >> /var/log/slep-tls-renew.log 2>&1
EOF
        chmod 644 /etc/cron.d/slep-tls-renew
        echo "[OK] Cron de renovación automática instalado en /etc/cron.d/slep-tls-renew"
    fi

elif [ "$MODE" = "letsencrypt" ]; then
    if [ "$EUID" -ne 0 ]; then
        echo "[ERROR] El modo letsencrypt requiere permisos de root (sudo)."
        exit 1
    fi
    if [ -z "$DOMAIN" ] || [ -z "$EMAIL" ]; then
        echo "[ERROR] Debe indicar --domain <dominio> y --email <correo> para modo letsencrypt."
        exit 1
    fi

    echo "=============================================================================="
    echo " [U3] Emitiendo certificado TLS con Let's Encrypt (Certbot) para: $DOMAIN"
    echo "=============================================================================="

    if ! command -v certbot &>/dev/null; then
        apt-get update -qq && apt-get install -y -qq certbot
    fi

    # Asegurar que exista un certificado bootstrap si Gateway aún no ha podido levantar
    if [ ! -f "$CERTS_DIR/fullchain.pem" ] || [ ! -f "$CERTS_DIR/privkey.pem" ]; then
        echo "[INFO] Generando certificado temporal bootstrap para levantar slep-gateway..."
        "$0" --mode openssl --cn "$DOMAIN" --days 7
    fi

    # Ejecutar desafío HTTP-01 usando el webroot servido por slep-gateway en :80
    certbot certonly --webroot \
        -w "$WEBROOT_DIR" \
        -d "$DOMAIN" \
        --email "$EMAIL" \
        --agree-tos \
        --non-interactive

    # Copiar certificados emitidos a la carpeta montada por slep-gateway
    cp -L "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" "$CERTS_DIR/fullchain.pem"
    cp -L "/etc/letsencrypt/live/${DOMAIN}/privkey.pem" "$CERTS_DIR/privkey.pem"
    fix_cert_permissions
    reload_gateway

    # Hook de post-renovación automática de Certbot
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    cat << EOF > /etc/letsencrypt/renewal-hooks/deploy/slep-gateway-reload.sh
#!/usr/bin/env bash
set -euo pipefail
cp -L "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" "${CERTS_DIR}/fullchain.pem"
cp -L "/etc/letsencrypt/live/${DOMAIN}/privkey.pem" "${CERTS_DIR}/privkey.pem"
chown 101:101 "${CERTS_DIR}/fullchain.pem" "${CERTS_DIR}/privkey.pem"
chmod 644 "${CERTS_DIR}/fullchain.pem"
chmod 640 "${CERTS_DIR}/privkey.pem"
docker exec slep-gateway nginx -s reload || docker restart slep-gateway
EOF
    chmod 750 /etc/letsencrypt/renewal-hooks/deploy/slep-gateway-reload.sh

    # Garantizar cron/timer de renovación automática
    cat << 'EOF' > /etc/cron.d/slep-tls-renew
# Renovación automática Let's Encrypt - SLEP Los Libertadores (Unidad 3)
0 3 * * * root certbot renew --quiet >> /var/log/slep-tls-renew.log 2>&1
EOF
    chmod 644 /etc/cron.d/slep-tls-renew

    echo "[OK] Certificado Let's Encrypt emitido y renovación automática configurada."
else
    echo "[ERROR] Modo inválido: $MODE (use 'openssl' o 'letsencrypt')."
    exit 1
fi

echo ""
echo "[OK] Detalle del certificado activo:"
openssl x509 -in "$CERTS_DIR/fullchain.pem" -noout -subject -issuer -dates
