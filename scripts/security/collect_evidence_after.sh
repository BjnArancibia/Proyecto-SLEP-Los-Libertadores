#!/usr/bin/env bash
# ==============================================================================
# Script Recolector de Evidencia Comparativa "DESPUÉS" (Unidad 3 - Parte D)
# SLEP Los Libertadores - Sistema de Gestión Patrimonial e Inventario
# ==============================================================================
# Uso en VM1: sudo ./scripts/security/collect_evidence_after.sh vm1
# Uso en VM2: sudo ./scripts/security/collect_evidence_after.sh vm2
#
# Genera en docs/evidencia/despues/ los archivos equivalentes a docs/evidencia/antes/:
#   - sshd_<nodo>_despues.txt
#   - fail2ban_<nodo>_despues.txt
#   - ufw_<nodo>_despues.txt
#   - docker_ps_<nodo>_despues.txt
#   - docker_seguridad_<nodo>_despues.txt
#   - headers_https_<nodo>_despues.txt
#   - lynis_<nodo>_despues.txt
#   - trivy_gateway_despues.txt y trivy_servicios_despues.txt (en vm1)
# ==============================================================================
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
    echo "[ERROR] Ejecutar con sudo: sudo $0 <vm1|vm2>"
    exit 1
fi

NODE="${1:-vm1}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT_DIR="$PROJECT_DIR/docs/evidencia/despues"

mkdir -p "$OUT_DIR"

echo "=============================================================================="
echo " [U3] Recolectando evidencia DESPUÉS para nodo: $NODE"
echo " Directorio de salida: $OUT_DIR"
echo "=============================================================================="

# 1. Configuración efectiva de OpenSSH
echo "[1/7] Capturando configuración efectiva de SSHD..."
{ date -u; sshd -T; } > "$OUT_DIR/sshd_${NODE}_despues.txt"

# 2. Estado de Fail2ban
echo "[2/7] Capturando estado de Fail2ban..."
{ date -u; fail2ban-client status; fail2ban-client status sshd; } > "$OUT_DIR/fail2ban_${NODE}_despues.txt" 2>&1 || true

# 3. Estado y reglas de Firewall UFW (default-deny)
echo "[3/7] Capturando reglas de Firewall UFW..."
{ date -u; ufw status verbose; } > "$OUT_DIR/ufw_${NODE}_despues.txt" 2>&1 || true

# 4. Contenedores activos y puertos expuestos
echo "[4/7] Capturando docker ps y postura de seguridad de contenedores..."
{ date -u; docker ps --format "table {{.Names}}\t{{.Image}}\t{{.Ports}}"; } > "$OUT_DIR/docker_ps_${NODE}_despues.txt"

{
    date -u
    docker inspect $(docker ps -q) --format '{{.Name}} | User: {{.Config.User}} | Privileged: {{.HostConfig.Privileged}} | CapDrop: {{.HostConfig.CapDrop}} | ReadOnly: {{.HostConfig.ReadonlyRootfs}} | SecOpt: {{.HostConfig.SecurityOpt}} | Nets: {{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}'
} > "$OUT_DIR/docker_seguridad_${NODE}_despues.txt"

# 5. Redirección HTTP->HTTPS y Cabeceras de Seguridad OWASP
echo "[5/7] Capturando cabeceras HTTP/HTTPS y redirección 301..."
{
    date -u
    echo "=== 1. Verificación redirección HTTP (80 -> 443) ==="
    curl -sSI http://127.0.0.1/ || true
    echo ""
    echo "=== 2. Verificación HTTPS (443) + Cabeceras OWASP + Server Tokens ==="
    curl -sSIk https://127.0.0.1/ || true
    echo ""
    echo "=== 3. Certificado TLS servido por slep-gateway ==="
    echo | openssl s_client -connect 127.0.0.1:443 -servername localhost 2>/dev/null | openssl x509 -noout -subject -issuer -dates || true
} > "$OUT_DIR/headers_https_${NODE}_despues.txt"

# 6. Auditoría Lynis
echo "[6/7] Ejecutando auditoría Lynis (esto tarda ~60 segundos)..."
if command -v lynis &>/dev/null; then
    lynis audit system --quick --no-colors > "$OUT_DIR/lynis_${NODE}_despues.txt" 2>&1 || true
    grep -E "Hardening index|Tests performed" "$OUT_DIR/lynis_${NODE}_despues.txt" || true
else
    echo "[WARN] Lynis no está instalado en este nodo. Instalar con: sudo apt install -y lynis"
fi

# 7. Escaneo Trivy (si está instalado y estamos en vm1)
echo "[7/7] Ejecutando escaneo Trivy de imágenes (HIGH,CRITICAL)..."
if command -v trivy &>/dev/null && [ "$NODE" = "vm1" ]; then
    { date -u; trivy image --severity HIGH,CRITICAL slep/gateway:1.0.0; } > "$OUT_DIR/trivy_gateway_despues.txt" 2>&1 || true

    : > "$OUT_DIR/trivy_servicios_despues.txt"
    for img in slep/backend-inventario:1.0.0 slep/backend-usuarios:1.0.0 slep/backend-flujos:1.0.0 slep/frontend:1.0.0; do
        {
            echo "=== IMAGEN: $img ==="
            date -u
            trivy image --severity HIGH,CRITICAL "$img"
        } >> "$OUT_DIR/trivy_servicios_despues.txt" 2>&1 || true
    done
else
    echo "[INFO] Trivy omitido (no instalado o nodo != vm1)."
fi

echo ""
echo "=============================================================================="
echo " [OK] Evidencia DESPUÉS generada en: $OUT_DIR"
echo " Comandos adicionales para ejecutar desde tu PC / máquina externa:"
echo "   - nmap -sV -Pn <IP_PUBLICA_VM1> > docs/evidencia/despues/nmap_vm1_despues.txt"
echo "   - nmap -sV -Pn <IP_PUBLICA_VM2> > docs/evidencia/despues/nmap_vm2_despues.txt"
echo "   - ./testssl.sh --protocols --ciphers --headers https://<IP_O_DOMINIO>:443 > docs/evidencia/despues/testssl_despues.txt"
echo "   - slowhttptest -c 200 -H -g -o slowhttp_despues -i 10 -r 50 -t GET -u https://<IP_O_DOMINIO>/ -x 24 -p 3"
echo "=============================================================================="
