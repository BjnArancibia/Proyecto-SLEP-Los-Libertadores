#!/usr/bin/env bash
# ==============================================================================
# Script de Configuración de Firewall UFW Default-Deny (Unidad 3 - Parte C)
# SLEP Los Libertadores - Sistema de Gestión Patrimonial e Inventario
# ==============================================================================
# Uso:
#   VM1 (Principal):
#     sudo ./scripts/security/configure_firewall.sh --role vm1 --peer-ip 172.31.21.168 [--admin-ip <TU_IP>/32] [--ssh-port 22]
#   VM2 (Réplica):
#     sudo ./scripts/security/configure_firewall.sh --role vm2 --peer-ip 172.31.18.160 [--admin-ip <TU_IP>/32] [--ssh-port 22]
#
# Política aplicada:
#   - Default DENY en todo tráfico entrante (incoming)
#   - Default ALLOW en tráfico saliente (outgoing)
#   - VM1: solo 80/tcp (redirección 301), 443/tcp (HTTPS), SSH restringido y 3306/tcp SOLO desde IP privada VM2
#   - VM2: solo SSH restringido y 80/443 desde red VPC interna (o ALB)
#   - Bloqueo explícito de puertos internos (9000 Portainer, 8000 APIs, 11434 Ollama)
# ==============================================================================
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
    echo "[ERROR] Este script debe ejecutarse con privilegios de root (sudo)."
    exit 1
fi

ROLE=""
SSH_PORT=22
ADMIN_IP="any"
PEER_IP=""
VPC_CIDR="172.31.0.0/16"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --role)
            ROLE="$2"
            shift 2
            ;;
        --ssh-port)
            SSH_PORT="$2"
            shift 2
            ;;
        --admin-ip)
            ADMIN_IP="$2"
            shift 2
            ;;
        --peer-ip)
            PEER_IP="$2"
            shift 2
            ;;
        --vpc-cidr)
            VPC_CIDR="$2"
            shift 2
            ;;
        *)
            echo "Argumento desconocido: $1"
            exit 1
            ;;
    esac
done

if [[ "$ROLE" != "vm1" && "$ROLE" != "vm2" ]]; then
    echo "[ERROR] Debe especificar --role vm1 o --role vm2"
    echo "Ejemplo VM1: sudo $0 --role vm1 --peer-ip 172.31.21.168 --admin-ip 200.x.x.x/32"
    echo "Ejemplo VM2: sudo $0 --role vm2 --peer-ip 172.31.18.160 --admin-ip 200.x.x.x/32"
    exit 1
fi

if ! command -v ufw &>/dev/null; then
    apt-get update -qq && apt-get install -y -qq ufw
fi

echo "=============================================================================="
echo " [U3] Configurando Firewall UFW (Default-Deny) para rol: $ROLE"
echo "=============================================================================="

# Reiniciar reglas limpias sin cerrar sesión actual todavía
ufw --force reset

# Política estricta default-deny entrante
ufw default deny incoming
ufw default allow outgoing
ufw logging medium

# ------------------------------------------------------------------------------
# 1. Regla de acceso administrativo SSH (SIEMPRE antes de habilitar UFW)
# ------------------------------------------------------------------------------
if [ "$ADMIN_IP" = "any" ]; then
    echo "[WARN] No se especificó --admin-ip. Aplicando rate-limit UFW en puerto SSH ${SSH_PORT}/tcp."
    echo "       Recuerde restringir la IP de origen en el Security Group de AWS o re-ejecutar con --admin-ip."
    ufw limit "${SSH_PORT}/tcp" comment "SSH rate-limited (restringir en AWS SG)"
else
    echo "[INFO] Restringiendo SSH (${SSH_PORT}/tcp) exclusivamente a origen: ${ADMIN_IP}"
    ufw allow from "$ADMIN_IP" to any port "$SSH_PORT" proto tcp comment "SSH administrativo restringido"
fi

# Permitir SSH desde nodo par dentro de la VPC (administración interna / bastión)
if [ -n "$PEER_IP" ]; then
    ufw allow from "$PEER_IP" to any port "$SSH_PORT" proto tcp comment "SSH interno desde nodo par VPC"
fi

# ------------------------------------------------------------------------------
# 2. Reglas específicas por rol de nodo
# ------------------------------------------------------------------------------
if [ "$ROLE" = "vm1" ]; then
    # Tráfico web perimetral hacia slep-gateway (80 redirige 301 a 443)
    ufw allow 80/tcp comment "HTTP Gateway (Redireccion 301 a HTTPS y ACME)"
    ufw allow 443/tcp comment "HTTPS/TLS Gateway Perimetral"

    # Acceso MySQL centralizado exclusivamente desde VM2 en red privada VPC
    if [ -n "$PEER_IP" ]; then
        ufw allow from "$PEER_IP" to any port 3306 proto tcp comment "MySQL centralizado solo desde VM2"
    else
        echo "[WARN] --peer-ip no indicado; puerto 3306 permanece cerrado desde el exterior (solo loopback 127.0.0.1)."
    fi

elif [ "$ROLE" = "vm2" ]; then
    # VM2 es réplica: solo acepta tráfico HTTP/HTTPS desde la VPC interna (ALB o VM1)
    ufw allow from "$VPC_CIDR" to any port 80 proto tcp comment "HTTP interno VPC hacia Gateway replica"
    ufw allow from "$VPC_CIDR" to any port 443 proto tcp comment "HTTPS interno VPC hacia Gateway replica"
fi

# ------------------------------------------------------------------------------
# 3. Activación de UFW y verificación
# ------------------------------------------------------------------------------
ufw --force enable

echo ""
echo "=============================================================================="
echo " [OK] Firewall UFW activo con política default-deny."
echo "=============================================================================="
ufw status verbose
