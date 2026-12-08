#!/usr/bin/env bash
# ==============================================================================
# Restauración de Respaldo Cifrado (AES-256-CBC + PBKDF2) o Comprimido - Unidad 3
# SLEP Los Libertadores - Sistema de Gestión Patrimonial e Inventario
# ==============================================================================
set -euo pipefail

if [ -z "${1:-}" ]; then
    echo "Uso: $0 <ruta_backup.sql.gz.enc | ruta_backup.sql.gz>"
    exit 1
fi

INPUT_FILE="$1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENV_FILE="$PROJECT_DIR/.env"

if [ ! -f "$INPUT_FILE" ]; then
    echo "[ERROR] Archivo de respaldo no encontrado: $INPUT_FILE"
    exit 1
fi

if [ ! -f "$ENV_FILE" ]; then
    echo "[ERROR] No se encontró $ENV_FILE."
    exit 1
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

# Verificar integridad SHA-256 si existe archivo de firma
if [ -f "${INPUT_FILE}.sha256" ]; then
    echo "[INFO] Verificando integridad SHA-256 del respaldo..."
    sha256sum -c "${INPUT_FILE}.sha256"
fi

restore_stream() {
    if command -v docker &>/dev/null && docker ps --format '{{.Names}}' | grep -q '^slep-database$'; then
        docker exec -i -e MYSQL_PWD="$DB_PASSWORD" slep-database \
            mysql -u "${DB_USERNAME:-slep_user}" "${DB_DATABASE:-slep_db}"
    else
        MYSQL_PWD="$DB_PASSWORD" mysql \
            -h "${DB_HOST:-127.0.0.1}" \
            -P "${DB_PORT:-3306}" \
            -u "${DB_USERNAME:-slep_user}" \
            "${DB_DATABASE:-slep_db}"
    fi
}

if [[ "$INPUT_FILE" == *.enc ]]; then
    if [ -z "${BACKUP_ENCRYPTION_PASSPHRASE:-}" ]; then
        echo "[ERROR] BACKUP_ENCRYPTION_PASSPHRASE no está definida en $ENV_FILE."
        exit 1
    fi
    echo "[INFO] Descifrando respaldo AES-256-CBC y restaurando en ${DB_DATABASE:-slep_db}..."
    openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 \
        -pass env:BACKUP_ENCRYPTION_PASSPHRASE \
        -in "$INPUT_FILE" \
        | gunzip -c \
        | restore_stream
else
    echo "[INFO] Descomprimiendo respaldo y restaurando en ${DB_DATABASE:-slep_db}..."
    gunzip -c "$INPUT_FILE" | restore_stream
fi

echo "[OK] Base de datos restaurada exitosamente desde: $INPUT_FILE"
