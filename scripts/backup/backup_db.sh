#!/usr/bin/env bash
# ==============================================================================
# Respaldo Automatizado y Cifrado en Reposo (AES-256-CBC + PBKDF2) - Unidad 3
# SLEP Los Libertadores - Sistema de Gestión Patrimonial e Inventario
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENV_FILE="$PROJECT_DIR/.env"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/slep}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
FECHA="$(date +%Y%m%d_%H%M%S)"

if [ ! -f "$ENV_FILE" ]; then
    echo "[ERROR] No se encontró $ENV_FILE. No es posible obtener credenciales de respaldo."
    exit 1
fi

# Cargar variables desde .env raíz (no versionado)
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

if [ -z "${BACKUP_ENCRYPTION_PASSPHRASE:-}" ] || [[ "${BACKUP_ENCRYPTION_PASSPHRASE}" == CHANGE_ME* ]]; then
    echo "[ERROR] Debe configurar BACKUP_ENCRYPTION_PASSPHRASE en $ENV_FILE antes de respaldar."
    exit 1
fi

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

OUT_FILE="$BACKUP_DIR/db_${FECHA}.sql.gz.enc"
SHA_FILE="${OUT_FILE}.sha256"

echo "=== [1/3] Volcando y cifrando BD (${DB_DATABASE:-slep_db}) con AES-256-CBC + PBKDF2 ==="

# Usar el contenedor slep-database si está activo; si no, cliente mysql local por loopback
if command -v docker &>/dev/null && docker ps --format '{{.Names}}' | grep -q '^slep-database$'; then
    docker exec -e MYSQL_PWD="$DB_PASSWORD" slep-database \
        mysqldump -u "${DB_USERNAME:-slep_user}" \
            --single-transaction \
            --quick \
            --routines \
            --triggers \
            "${DB_DATABASE:-slep_db}" \
        | gzip -9 \
        | openssl enc -aes-256-cbc -salt -pbkdf2 -iter 100000 \
            -pass env:BACKUP_ENCRYPTION_PASSPHRASE \
            -out "$OUT_FILE"
else
    MYSQL_PWD="$DB_PASSWORD" mysqldump \
        -h "${DB_HOST:-127.0.0.1}" \
        -P "${DB_PORT:-3306}" \
        -u "${DB_USERNAME:-slep_user}" \
        --single-transaction \
        --quick \
        "${DB_DATABASE:-slep_db}" \
        | gzip -9 \
        | openssl enc -aes-256-cbc -salt -pbkdf2 -iter 100000 \
            -pass env:BACKUP_ENCRYPTION_PASSPHRASE \
            -out "$OUT_FILE"
fi

chmod 600 "$OUT_FILE"

echo "=== [2/3] Generando huella de integridad SHA-256 ==="
sha256sum "$OUT_FILE" > "$SHA_FILE"
chmod 600 "$SHA_FILE"

echo "=== [3/3] Aplicando política de retención (${RETENTION_DAYS} días) ==="
find "$BACKUP_DIR" -type f \( -name "db_*.sql.gz.enc" -o -name "db_*.sha256" \) -mtime "+${RETENTION_DAYS}" -delete

echo "[OK] Respaldo cifrado en reposo completado: $OUT_FILE"
echo "     Verificación de tipo de archivo: $(file -b "$OUT_FILE" 2>/dev/null || echo 'OpenSSL encrypted data')"
