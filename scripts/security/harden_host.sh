#!/usr/bin/env bash
# ==============================================================================
# Script de Hardening de Sistema Operativo, SSH y Kernel (Unidad 3 - Parte A)
# SLEP Los Libertadores - Sistema de Gestión Patrimonial e Inventario
# ==============================================================================
# Uso:
#   sudo ./scripts/security/harden_host.sh [--ssh-port 22]
#
# Acciones aplicadas:
#   1. Actualización de paquetes del SO y actualizaciones automáticas de seguridad
#   2. Hardening de OpenSSH (sin root, solo llave pública, MaxAuthTries 3, timeouts, sin forwarding)
#   3. Instalación y configuración de Fail2ban contra fuerza bruta SSH
#   4. Endurecimiento de parámetros del kernel vía sysctl (red + memoria + filesystem)
#   5. Deshabilitación de protocolos de red innecesarios (dccp, sctp, rds, tipc)
#   6. Banners legales institucionales (/etc/issue y /etc/issue.net)
#   7. Herramientas de auditoría y detección (auditd, sysstat, acct, rkhunter, debsums)
# ==============================================================================
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
    echo "[ERROR] Este script debe ejecutarse con privilegios de root (sudo)."
    exit 1
fi

SSH_PORT=22
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ssh-port)
            SSH_PORT="$2"
            shift 2
            ;;
        *)
            echo "Argumento desconocido: $1"
            echo "Uso: sudo $0 [--ssh-port 22]"
            exit 1
            ;;
    esac
done

echo "=============================================================================="
echo " [U3] Iniciando Hardening de Host (Ubuntu 24.04 LTS) - Puerto SSH: $SSH_PORT"
echo "=============================================================================="

# ------------------------------------------------------------------------------
# 1. Actualización del sistema y herramientas de seguridad / auditoría
# ------------------------------------------------------------------------------
echo "[1/7] Actualizando paquetes e instalando herramientas de seguridad..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get upgrade -y -qq
apt-get install -y -qq \
    fail2ban \
    ufw \
    unattended-upgrades \
    auditd \
    audispd-plugins \
    sysstat \
    acct \
    rkhunter \
    debsums \
    apt-show-versions \
    libpam-pwquality

# Habilitar actualizaciones de seguridad desatendidas
dpkg-reconfigure -f noninteractive unattended-upgrades || true
systemctl enable --now auditd || true
systemctl enable --now sysstat || true
systemctl enable --now acct || true

# Habilitar sysstat en /etc/default/sysstat si existe
if [ -f /etc/default/sysstat ]; then
    sed -i 's/ENABLED="false"/ENABLED="true"/' /etc/default/sysstat
    systemctl restart sysstat || true
fi

# ------------------------------------------------------------------------------
# 2. Banners legales institucionales (Lynis BANN-7126 y BANN-7130)
# ------------------------------------------------------------------------------
echo "[2/7] Configurando banners legales institucionales..."
cat << 'EOF' > /etc/issue
********************************************************************************
* ACCESO RESTRINGIDO - SLEP LOS LIBERTADORES (Licitación 1305541-3-LE26)       *
* Este sistema es de uso exclusivo para personal autorizado. Toda actividad    *
* es monitoreada y auditada conforme a la normativa vigente (Ley 21.040).      *
* El acceso no autorizado será sancionado legalmente.                          *
********************************************************************************
EOF
cp /etc/issue /etc/issue.net
chmod 644 /etc/issue /etc/issue.net

# ------------------------------------------------------------------------------
# 3. Hardening de OpenSSH (Parte A - 3.1 y controles Lynis SSH-7408)
# ------------------------------------------------------------------------------
echo "[3/7] Aplicando configuración endurecida de OpenSSH..."
mkdir -p /etc/ssh/sshd_config.d

cat << EOF > /etc/ssh/sshd_config.d/99-slep-hardening.conf
# Hardening SSH - Unidad 3 SLEP Los Libertadores
Port ${SSH_PORT}
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
MaxAuthTries 3
MaxSessions 2
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
X11Forwarding no
AllowTcpForwarding no
AllowAgentForwarding no
PermitTunnel no
TCPKeepAlive no
DebianBanner no
LogLevel VERBOSE
Banner /etc/issue.net
EOF

chmod 600 /etc/ssh/sshd_config.d/99-slep-hardening.conf
chmod 600 /etc/ssh/sshd_config

# Validar sintaxis ANTES de recargar para evitar pérdida de acceso remoto
if sshd -t; then
    echo "[OK] Configuración SSH validada correctamente."
    systemctl reload ssh || systemctl reload sshd
else
    echo "[ERROR] Error en la configuración SSH. Revirtiendo archivo de hardening..."
    rm -f /etc/ssh/sshd_config.d/99-slep-hardening.conf
    exit 1
fi

# ------------------------------------------------------------------------------
# 4. Protección contra fuerza bruta con Fail2ban
# ------------------------------------------------------------------------------
echo "[4/7] Configurando Fail2ban para protección SSH..."
cat << EOF > /etc/fail2ban/jail.local
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 3
backend  = systemd

[sshd]
enabled  = true
port     = ${SSH_PORT}
mode     = aggressive
EOF

systemctl enable --now fail2ban
systemctl restart fail2ban

# ------------------------------------------------------------------------------
# 5. Endurecimiento de Kernel vía sysctl (Lynis KRNL-6000)
# ------------------------------------------------------------------------------
echo "[5/7] Aplicando endurecimiento de kernel (sysctl)..."
cat << 'EOF' > /etc/sysctl.d/99-slep-hardening.conf
# Protección de red contra SYN flood, spoofing y redirecciones ICMP
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0

# Restricción de exposición de punteros y logs del kernel
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
kernel.sysrq = 0
kernel.core_uses_pid = 1
fs.suid_dumpable = 0
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
EOF

sysctl --system >/dev/null

# ------------------------------------------------------------------------------
# 6. Deshabilitar protocolos de kernel innecesarios (Lynis NETW-3200)
# ------------------------------------------------------------------------------
echo "[6/7] Bloqueando módulos de protocolos de red innecesarios..."
cat << 'EOF' > /etc/modprobe.d/99-slep-disable-protocols.conf
install dccp /bin/true
install sctp /bin/true
install rds /bin/true
install tipc /bin/true
EOF

# ------------------------------------------------------------------------------
# 7. Permisos restrictivos en archivos críticos y base de rkhunter
# ------------------------------------------------------------------------------
echo "[7/7] Endureciendo permisos de cron/umask y actualizando rkhunter..."
chmod 600 /etc/crontab || true
chmod 700 /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/cron.monthly /etc/cron.weekly || true

# Ajustar UMASK por defecto a 027 en /etc/login.defs (Lynis AUTH-9328)
if [ -f /etc/login.defs ]; then
    sed -i 's/^UMASK[[:space:]]*022/UMASK\t\t027/' /etc/login.defs
fi

# Actualizar propiedades base de rkhunter (sin fallar si no hay actualización remota)
rkhunter --propupd --quiet || true

echo ""
echo "=============================================================================="
echo " [OK] Hardening del host completado con éxito."
echo " Verificaciones recomendadas:"
echo "   - sudo sshd -T | grep -E 'permitrootlogin|passwordauth|maxauthtries|x11|forwarding|loglevel'"
echo "   - sudo fail2ban-client status sshd"
echo "   - sudo lynis audit system --quick"
echo "=============================================================================="
