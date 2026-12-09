# Informe Técnico de Seguridad, Hardening y Defensa Perimetral — Unidad 3

**Proyecto:** Sistema de Gestión Patrimonial e Inventario (SLEP Los Libertadores)  
**Licitación Pública:** ID `1305541-3-LE26`  
**Equipo:** Benjamín Arancibia y Matías Valenzuela  
**Profesor:** Ricardo Pérez  
**Asignatura:** Administración de Redes y Sistemas Computacionales  
**Dominio Público HTTPS:** https://slep-libertadores-u3.duckdns.org  
**Repositorio:** [BjnArancibia/Proyecto-SLEP-Los-Libertadores](https://github.com/BjnArancibia/Proyecto-SLEP-Los-Libertadores)

## 1. Arquitectura Final en AWS, Migración e Identidad (Parte A)

### 1.1 Evolución desde Unidades 1 y 2 hacia AWS

En la Unidad 1 la plataforma se desplegó de forma nativa en Google Cloud Platform, y en la Unidad 2 se refactorizó hacia una arquitectura desacoplada de 8 microservicios containerizados orquestados con Docker Compose. Para la Unidad 3, la solución completa fue migrada a Amazon Web Services (AWS — región `us-east-1`) sobre una Virtual Private Cloud (VPC) dedicada (vpc-09e59b70725c64f73), abandonando la VPC por defecto (`172.31.0.0/16`) utilizada únicamente durante la captura de línea base inicial (`antes/`).

### 1.2 Especificación de Nodos, Subredes y Enrutamiento (VPC)

| Parámetro de Infraestructura     | Nodo Perimetral (vm-principal-slep-u3)                                                           | Nodo Privado (vm-privada-slep-u3)                                       |
| :------------------------------- | :----------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------- |
| **ID de Instancia EC2**          | i-0cdf07f8570d50ebf                                                                              | i-005f257b7afb666a2                                                     |
| **Tipo de Instancia / Hardware** | `t3.medium` (2 vCPU, 4 GiB RAM, EBS 20 GiB)                                                      | `t3.medium` (2 vCPU, 4 GiB RAM, EBS 30 GiB)                             |
| **Sistema Operativo**            | Ubuntu Server 24.04 LTS (x86_64)                                                                 | Ubuntu Server 24.04 LTS (x86_64)                                        |
| **Subred VPC (10.0.0.0/16)**     | slep-u3-subnet-publica (10.0.50.0/24)                                                            | slep-u3-subnet-privada (10.0.60.0/24)                                   |
| **Tabla de Rutas (Route Table)** | Ruta local `10.0.0.0/16` + salida `0.0.0.0/0` vía Internet Gateway )                             | Ruta local `10.0.0.0/16` (sin ruta a internet)                          |
| **Dirección IPv4 Privada**       | `10.0.50.244`                                                                                    | `10.0.60.240`                                                           |
| **Dirección IPv4 Pública / DNS** | `98.92.60.180` (slep-libertadores-u3.duckdns.org)                                                | Ninguna (`-`) — No alcanzable desde Internet                            |
| **Security Group Asignado**      | sg-slep-gateway (sg-08893f36c96010ce6)                                                           | sg-slep-backend (sg-0ac6454fab8d21962)                                  |
| **Rol Funcional**                | Gateway TLS (Nginx), Frontend SPA (Angular 22), 3 APIs Laravel 11, MySQL 8.0, Ollama y Portainer | Nodo interno aislado de respaldo/procesamiento privado dentro de la VPC |

### 1.3 Justificación de Hardware, NAT y Control de Costos

- **Dimensionamiento (t3.medium):** La ejecución simultánea del motor de base de datos relacional (MySQL 8.0), tres instancias de PHP/Laravel y el servidor de inferencia de lenguaje (Ollama) demanda al menos 4 GiB de memoria RAM. En **docker-compose.yml** se ajustó el límite de cómputo de slep-ollama a **cpus: '1.50'** y **memory: 5120M** (con reserva de **0.50** vCPU) para garantizar estabilidad sobre los 2 vCPUs disponibles sin saturar el host.
- **Estrategia de NAT y ahorro de costos:** Durante el aprovisionamiento inicial de la subred privada (10.0.60.0/24) se empleó temporalmente un NAT Gateway zonal (**nat-191989dfb77ac985e**) para la descarga inicial de paquetes base, y posteriormente se eliminó el NAT Gateway manteniendo la subred privada sin ruta hacia Internet. De este modo, `vm-privada-slep-u3` conserva conectividad interna con `vm-principal-slep-u3` (`10.0.0.0/16`), evita cargos continuos por hora de NAT Gateway en AWS Academy y reduce a cero su exposición hacia redes externas.

### 1.4 Diagrama de Arquitectura VPC, Subredes, Rutas y Terminación TLS

```text
                        [ Usuarios / Navegadores Web ]
                                       │
                        HTTPS (443/tcp) / HTTP (80 -> 301)
                     DNS: slep-libertadores-u3.duckdns.org
                                       |
                                       V
┌──────────────────────────────────────────────────────────────────────────────┐
│ AWS VPC: vpc-09e59b70725c64f73 (CIDR: 10.0.0.0/16)                           │
│                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────┐  │
│  │ Subred Pública: slep-u3-subnet-publica (10.0.50.0/24)                  │  │
│  │ Tabla de Rutas: 10.0.0.0/16 -> local | 0.0.0.0/0 -> Internet Gateway   │  │
│  │                                                                        │  │
│  │  VM 1: vm-principal-slep-u3 (i-0cdf07f8570d50ebf)                      │  │
│  │  IP Pública: 98.92.60.180  |  IP Privada: 10.0.50.244                  │  │
│  │  Security Group: sg-slep-gateway (80, 443, SSH 22 solo desde Admin/32) │  │
│  │                                                                        │  │
│  │  ┌──────────────────────────────────────────────────────────────────┐  │  │
│  │  │ [slep-gateway: Nginx 1.28 Unprivileged] ◄── TERMINACIÓN TLS      │  │  │
│  │  │  • Certificado Let's Encrypt (TLS 1.2 / 1.3)                     │  │  │
│  │  │  • Cabeceras OWASP + Rate Limiting (Mitigación DoS/Slowloris)    │  │  │
│  │  └──────┬──────────────────────────┬───────────────────────────┬────┘  │  │
│  │         │ Tráfico interno HTTP     │ Tráfico interno HTTP      │       │  │
│  │         V (sin cifrar en puente)   V (sin cifrar en puente)    │       │  │
│  │  ┌─────────────────────┐    ┌──────────────────────────────┐   │       │  │
│  │  │ Red: slep-public    │    │ Red: slep-internal           │   │       │  │
│  │  │ • slep-frontend     │    │ • slep-api-usuarios (:8000)  │   │       │  │
│  │  │ • slep-monitoring   │    │ • slep-api-inventario (:8000)│   │       │  │
│  │  │   (Portainer :9000) │    │ • slep-api-flujos (:8000)    │   │       │  │
│  │  └─────────────────────┘    └──────────────┬───────────────┘   │       │  │
│  │                                            │ SQL (3306) / IA   │       │  │
│  │                                            V                   │       │  │
│  │                             ┌──────────────────────────────┐   │       │  │
│  │                             │ Red: slep-data (Aislada)     │   │       │  │
│  │                             │ • slep-database (MySQL 8.0)  │   │       │  │
│  │                             │ • slep-ollama (qwen2.5:1.5b) │   │       │  │
│  │                             └──────────────────────────────┘   │       │  │
│  └────────────────────────────────────────────┬───────────────────────────┘  │
│                                               │                              │
│                                               │ Tráfico Privado (10.0.0.0/16)│
│                                               V                              │
│  ┌────────────────────────────────────────────────────────────────────────┐  │
│  │ Subred Privada: slep-u3-subnet-privada (10.0.60.0/24)                  │  │
│  │ Tabla de Rutas: 10.0.0.0/16 -> local (Sin ruta 0.0.0.0/0 a Internet)   │  │
│  │                                                                        │  │
│  │  VM 2: vm-privada-slep-u3 (i-005f257b7afb666a2)                        │  │
│  │  IP Pública: Ninguna (-)   |  IP Privada: 10.0.60.240                  │  │
│  │  Security Group: sg-slep-backend (Inbound SOLO desde sg-slep-gateway)  │  │
│  └────────────────────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────────────────────┘
```

### 1.5 Correspondencia entre Subredes VPC y Redes Segmentadas de Docker

Para reforzar el aislamiento de red de la Unidad 2 dentro de AWS, la arquitectura aplica segmentación en dos niveles:

1. **Nivel Perimetral (AWS VPC):** Separa el plano de exposición (`10.0.50.0/24`, con salida a Internet Gateway) del plano privado (`10.0.60.0/24`, sin dirección IP pública).
2. **Nivel de Contenedores (docker-compose.yml):** Divide el clúster en tres redes bridge dedicadas:
   - `slep-public`: Equivalente lógico a la subred pública, conecta únicamente al proxy inverso (slep-gateway), el frontend estático (slep-frontend) y el panel de monitoreo (slep-monitoring).
   - `slep-internal`: Equivalente a la capa de aplicación; conecta el gateway con los tres microservicios (api-usuarios, api-inventario, api-flujos).
   - `slep-data`: Equivalente a la subred privada de persistencia; aloja slep-database y slep-ollama sin exposición de puertos al host ni contacto directo con slep-public.

### 1.6 Identidad, Control de Acceso (IAM) y Etiquetado de Recursos

- **Principio de mínimo privilegio y cero credenciales incrustadas:** Ninguna imagen Docker, archivo de código fuente ni variable de entorno versionada contiene llaves de acceso de AWS (AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY).
- **Gestión de IAM en AWS Academy Learner Lab:** Se evidenció la restricción de la creación de roles y políticas personalizadas (iam:CreateRole denegado, documentado en docs/evidencia/antes/vm-principal-seguridad.png). Para respetar las reglas, las instancias operan sin llaves IAM estáticas y los respaldos se cifran localmente con **AES-256-CBC** en almacenamiento protegido del host.
- **Etiquetado (Tags):** Todos los recursos creados en AWS fueron identificados mediante etiquetas (Name: vm-principal-slep-u3, vm-privada-slep-u3, slep-u3-subnet-publica, slep-u3-subnet-privada) para asegurar trazabilidad de propiedad del Equipo y del proyecto SLEP.

---

## 2. Hardening de Instancias, Acceso Remoto y Contenedores (Parte B)

### 2.1 Hardening del Sistema Operativo y Acceso Remoto (SSH)

Todas las medidas a nivel de host fueron automatizadas mediante `scripts/security/harden_host.sh` y aplicadas en ambas instancias (`vm-principal-slep-u3` y `vm-privada-slep-u3`):

| Control / Directiva                 | Archivo de Configuración                         | Valor Aplicado                                                                                                                  | Justificación de Seguridad                                                                                                |
| :---------------------------------- | :----------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------------------------------------ |
| **Bloqueo de usuario root**         | `/etc/ssh/sshd_config.d/99-slep-hardening.conf`  | `PermitRootLogin no`                                                                                                            | Impide ataques directos contra la cuenta privilegiada del sistema.                                                        |
| **Autenticación por llave Ed25519** | `/etc/ssh/sshd_config.d/99-slep-hardening.conf`  | `PubkeyAuthentication yes`<br>`PasswordAuthentication no`<br>`KbdInteractiveAuthentication no`                                  | Elimina el riesgo de compromiso por contraseñas débiles; acceso exclusivo mediante llaves asimétricas Ed25519.            |
| **Límites de sesión e intentos**    | `/etc/ssh/sshd_config.d/99-slep-hardening.conf`  | `MaxAuthTries 3`<br>`MaxSessions 2`<br>`LoginGraceTime 30`<br>`ClientAliveInterval 300`<br>`ClientAliveCountMax 2`              | Limita intentos fallidos por conexión y cierra sesiones inactivas tras 10 minutos.                                        |
| **Bloqueo de túneles y banners**    | `/etc/ssh/sshd_config.d/99-slep-hardening.conf`  | `AllowTcpForwarding no`<br>`X11Forwarding no`<br>`DebianBanner no`<br>`Banner /etc/issue.net`                                   | Reduce vectores de pivoteo lateral y oculta la versión exacta del SO mostrando el aviso legal institucional (Ley 21.040). |
| **Protección contra fuerza bruta**  | `/etc/fail2ban/jail.local`                       | `bantime = 1h`<br>`findtime = 10m`<br>`maxretry = 3` (`mode = aggressive`)                                                      | Bloquea automáticamente a nivel de firewall cualquier origen que supere 3 intentos fallidos de SSH en 10 minutos.         |
| **Endurecimiento de Kernel**        | `/etc/sysctl.d/99-slep-hardening.conf`           | `net.ipv4.tcp_syncookies = 1`<br>`net.ipv4.conf.all.rp_filter = 1`<br>`kernel.kptr_restrict = 2`<br>`kernel.dmesg_restrict = 1` | Mitiga ataques y exposición de direcciones de memoria del kernel.                                                         |
| **Protocolos de red obsoletos**     | `/etc/modprobe.d/99-slep-disable-protocols.conf` | `install dccp/sctp/rds/tipc /bin/true`                                                                                          | Deshabilita módulos de transporte de kernel innecesarios.                                                                 |
| **Actualizaciones y auditoría**     | `unattended-upgrades`, `auditd`, `rkhunter`      | Habilitados vía `systemd`                                                                                                       | Automatiza parches críticos de seguridad del SO y mantiene auditoría de llamadas del sistema e integridad de binarios.    |

### 2.2 Hardening de Servicios y Contenedores (docker-compose.yml y gateway.conf)

- **Imágenes con versión fija y fuentes oficiales:** Se prohibió el uso de la etiqueta **:latest** en toda la infraestructura, fijando versiones auditables y estables.
- **Ejecución sin privilegios (non-root) y aislamiento de runtime:**
  - slep-gateway y slep-frontend ejecutan bajo el usuario no privilegiado nginx (UID 101) utilizando la imagen oficial nginx-unprivileged.
  - Los tres microservicios backend (api-usuarios, api-inventario, api-flujos) compilan dependencias en una etapa intermedia (composer*builder — \_multi-stage build*) y ejecutan en producción bajo www-data.
  - Ningún contenedor opera con privileged: true ni monta el socket `/var/run/docker.sock`.
  - Solo el contenedor slep-gateway publica puertos hacia `0.0.0.0` (`80:8080` y `443:8443`), los restantes 7 contenedores carecen de mapeo ports: y se comunican únicamente a través de las redes internas de Docker.
- **Ocultamiento de versión y cabeceras OWASP en infrastructure/proxy/gateway.conf:**
  - `server_tokens off;` en Nginx y `proxy_hide_header X-Powered-By;` evitan divulgar versiones de Nginx y PHP/Laravel.
  - Cabeceras HTTP de seguridad inyectadas en todas las respuestas HTTPS:
    ```nginx
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Content-Security-Policy "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net; font-src 'self' data: https://cdn.jsdelivr.net; img-src 'self' data: blob:; connect-src 'self' wss: https:; frame-ancestors 'self';" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;
    ```

### 2.3 Auditorías de Hardening e Imágenes (Lynis y Trivy)

- **Lynis (Auditoría de Sistema Operativo):** Ejecutado antes (docs/evidencia/antes/lynis_vm1_antes.txt) y después (docs/evidencia/despues/lynis_vm1_despues.txt), logrando un incremento medible en el **Hardening Index** de 64 a 78 (+14 puntos tras el hardening de host; 73 en la medición posterior tras instalar paquetes adicionales de servicios/Certbot, con 268 pruebas ejecutadas).
- **Trivy (Análisis de Vulnerabilidades en Imágenes):** Ejecutado sobre slep/gateway:1.0.0, slep/frontend:1.0.0 y los tres microservicios backend (trivy_gateway_despues.txt y trivy_servicios_despues.txt) tras actualizar los paquetes base de Alpine 3.23 (apk update && apk upgrade --no-cache) en los respectivos Dockerfile.

---

## 3. Criptografía, Gestión de Secretos y Mapa Criptográfico (Parte C)

### 3.1 Cifrado en Tránsito (HTTPS/TLS 1.2 y 1.3) y Renovación Automática

- **Redirección forzada HTTP $\rightarrow$ HTTPS:** El bloque server en puerto 8080 (mapeado a 80/tcp) responde return 301 https://$host$request_uri; para toda petición entrante, habilitando exclusivamente /.well-known/acme-challenge/ para la validación HTTP-01 de Certbot.
- **Certificado Público Let's Encrypt + DuckDNS:** Se vinculó el dominio slep-libertadores-u3.duckdns.org a la IPv4 pública `98.92.60.180` y se emitió un certificado digital válido firmado por \*\*Let's Encrypt mediante scripts/security/setup_tls.sh --mode letsencrypt (vigente del 9 de diciembre de 2026 al 9 de marzo de 2027).
- **Mecanismo de renovación automática:** El script instaló la tarea programada `/etc/cron.d/slep-tls-renew` (`0 3 * * * root certbot renew --quiet`) junto con el _deploy hook_ `/etc/letsencrypt/renewal-hooks/deploy/slep-gateway-reload.sh`, que copia automáticamente los certificados renovados hacia infrastructure/proxy/certs/, ajusta permisos para UID 101 (chmod 640 privkey.pem) y recarga Nginx sin interrupción (docker exec slep-gateway nginx -s reload).
- **Endurecimiento del protocolo TLS (gateway.conf):** Se deshabilitaron SSLv3, TLS 1.0 y TLS 1.1, restringiendo la negociación únicamente a **TLSv1.2 y TLSv1.3** con _cipher suites_ modernas con _Forward Secrecy_ (ECDHE-ECDSA/RSA-AES128/256-GCM-SHA256/384 y CHACHA20-POLY1305) y ssl_session_tickets off. La verificación con openssl s_client confirma el rechazo explícito de -tls1_1 y la negociación exitosa sobre TLS 1.3 / TLS 1.2 con cadena verificada (Verify return code: 0 (ok)).
- **Terminación TLS y tráfico interno:** La terminación TLS ocurre en slep-gateway. Los tramos internos entre el gateway, los microservicios Laravel y MySQL cursan sin cifrar sobre las redes bridge privadas slep-internal y slep-data dentro del mismo host endurecido, se documenta este comportamiento como riesgo controlado dado que dichas redes están aisladas de Internet y sin puertos expuestos.

### 3.2 Gestión de Secretos, Rotación e Integridad del Historial Git

- **Almacenamiento seguro en runtime:** Todas las credenciales sensibles (APP*KEY, DB_PASSWORD, MYSQL_ROOT_PASSWORD, BACKUP_ENCRYPTION_PASSPHRASE) residen en el archivo `.env` local con permisos estrictos, excluido del control de versiones en `.gitignore`. Al desplegar en un entorno limpio, scripts/deploy/deploy.sh genera automáticamente valores criptográficos aleatorios mediante `openssl rand` y bloquea el despliegue si detecta placeholders `CHANGE_ME*`.
- **Auditoría del historial de Git:** Se verificó el historial completo de commits (docs/evidencia/despues/git_historial_secretos_despues.txt) comprobando que ningún archivo `.env`, llave privada `.pem` ni credencial de AWS ha sido versionado en el repositorio.
- **Procedimiento de rotación ante compromiso:**
  1. Generar nuevas claves con openssl rand -hex 24 y actualizar `.env`.
  2. Actualizar la credencial en el motor de base de datos (ALTER USER 'slep_user'@'%' IDENTIFIED BY '<NUEVA_CLAVE>'; FLUSH PRIVILEGES;).
  3. Ejecutar `./scripts/deploy/deploy.sh` para recrear los contenedores con las nuevas variables inyectadas y generar un nuevo respaldo cifrado con `sudo ./scripts/backup/backup_db.sh`.

### 3.3 Cifrado en Reposo y Procedimiento de Recuperación ante Desastres

- **Respaldos cifrados AES-256-CBC + PBKDF2 (scripts/backup/backup_db.sh):** Cada volcado lógico de slep_db se comprime con gzip -9 y se cifra mediante OpenSSL con **AES-256-CBC**, derivación de clave **PBKDF2 (100.000 iteraciones)** y sal aleatoria (-salt), almacenándose en `/var/backups/slep/db_YYYYMMDD_HHMMSS.sql.gz.enc` (chmod 600) junto con su suma de verificación **`SHA-256`** y retención automática de 7 días.

```text
[MySQL: slep_db] ──(mysqldump)──► [gzip -9] ──(OpenSSL AES-256-CBC + PBKDF2 + Salt)──► db_*.sql.gz.enc (chmod 600)
                                                                                              │
                                                                                     (sha256sum)
                                                                                              V
                                                                                  db_*.sql.gz.enc.sha256
```

- **Procedimiento de Restauración (scripts/restore/restore_db.sh):**
  1. Verificar integridad del respaldo antes de restaurar: `sha256sum -c /var/backups/slep/db_<FECHA>.sql.gz.enc.sha256`.
  2. Descifrar, descomprimir e inyectar en el contenedor `slep-database` ejecutando:
     ```bash
     sudo ./scripts/restore/restore_db.sh /var/backups/slep/db_<FECHA>.sql.gz.enc
     ```
     (Internamente ejecuta `openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 -pass env:BACKUP_ENCRYPTION_PASSPHRASE | gunzip | docker exec -i slep-database mysql ...`).

### 3.4 Inventario de Datos Sensibles (Ley N° 19.628 / Ley N° 21.040)

| Dato Sensible                                       | Clasificación                 | Ubicación / Almacenamiento                               | Protección en Tránsito                     | Protección en Reposo                                              | Control de Acceso                                          |
| :-------------------------------------------------- | :---------------------------- | :------------------------------------------------------- | :----------------------------------------- | :---------------------------------------------------------------- | :--------------------------------------------------------- |
| **Contraseñas de usuarios institucionales**         | Confidencial                  | Tabla `users` (columna `password`) en MySQL (`slep_db`)  | HTTPS/TLS 1.2–1.3 (`POST /api/auth/login`) | Hash adaptativo **Bcrypt** + respaldo cifrado **AES-256-CBC**     | Solo microservicio `api-usuarios`                          |
| **Tokens de sesión Bearer (Sanctum)**               | Confidencial                  | Tabla `personal_access_tokens` en MySQL                  | Cabecera `Authorization: Bearer` sobre TLS | Hash **SHA-256** en BD + expiración de sesión                     | Propietario autenticado                                    |
| **Identidad de funcionarios, custodios y bitácora** | Datos Personales (Ley 19.628) | Tablas `users`, `movimientos`, `bitacora_transacciones`  | HTTPS/TLS 1.2–1.3                          | Aislamiento en red `slep-data` + respaldo cifrado **AES-256-CBC** | RBAC institucional (Solicitante, Aprobador, Bodega, Admin) |
| **Llaves privadas TLS y SSH**                       | Crítico / Infraestructura     | `/etc/letsencrypt/live/`, `certs/privkey.pem`, `~/.ssh/` | No se transmiten por red                   | Permisos POSIX estrictos (`600`/`640`), excluidas de Git          | Exclusivo `root` / `ubuntu`                                |
| **Credenciales de aplicación y BD (`.env`)**        | Crítico / Infraestructura     | `/home/ubuntu/slep-u3/.env`                              | Inyección local en memoria de contenedores | Permisos `600`, fuera de Git                                      | Administrador del sistema                                  |

### 3.5 Mapa Criptográfico de la Solución

| Uso en la Solución                   | Algoritmo / Protocolo                         | Tipo de Criptografía                                                       | Generación y Almacenamiento de Llave                                                                                    | Mecanismo de Renovación / Rotación                                         |
| :----------------------------------- | :-------------------------------------------- | :------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------- |
| **Autenticación administrativa SSH** | Ed25519 (`ssh-ed25519`)                       | Asimétrica (Curva elíptica)                                                | Generada localmente (`ssh-keygen -t ed25519`) con _passphrase_; clave pública en `~/.ssh/authorized_keys` (`chmod 600`) | Rotación manual por par de llaves individuales de cada integrante          |
| **Cifrado de tráfico Web (HTTPS)**   | TLS 1.2 / TLS 1.3 + ECDSA/RSA (Let's Encrypt) | Híbrida (Asimétrica en _handshake_ + Simétrica AES-GCM/ChaCha20 en sesión) | Emitida vía Certbot ACME HTTP-01; llave privada en `/etc/letsencrypt/live/` y `certs/privkey.pem` (`chmod 640`)         | Renovación automática diaria vía `/etc/cron.d/slep-tls-renew` cada 60 días |
| **Cifrado de respaldos de BD**       | AES-256-CBC + PBKDF2 (`100.000` iter.) + Salt | Simétrica                                                                  | Clave `BACKUP_ENCRYPTION_PASSPHRASE` generada con `openssl rand -hex 24` en `.env` (`chmod 600`)                        | Rotación manual en `.env` y ejecución inmediata de `backup_db.sh`          |
| **Integridad de respaldos**          | SHA-256 (`sha256sum`)                         | Función _Hash_ criptográfica                                               | Calculada sobre el archivo cifrado `.enc` y guardada en `.sha256` (`chmod 600`)                                         | Regenerada automáticamente en cada ejecución de `backup_db.sh`             |
| **Almacenamiento de contraseñas**    | Bcrypt (cost factor 12)                       | Función _Hash_ con sal                                                     | Derivada por Laravel al registrar/actualizar usuarios; almacenada en columna `password`                                 | Re-hash automático al cambiar contraseña del usuario                       |
| **Tokens de autenticación API**      | Laravel Sanctum (SHA-256)                     | Función _Hash_ + Token aleatorio                                           | Generado en servidor al autenticar; hash SHA-256 guardado en `personal_access_tokens`                                   | Revocación al cerrar sesión (`logout`) o expiración                        |

---

## 4. Firewall Perimetral y Segmentación de Red (Parte D)

### 4.1 Diagrama de Encadenamiento de Security Groups (AWS)

```text
[ Internet (0.0.0.0/0) ] ──(TCP 80, 443)──► ┌─────────────────────────────┐
                                            │   SG: sg-slep-gateway       │
[ IP Admin (181.163.210.1/32) ] ─(TCP 22)─► │   (sg-08893f36c96010ce6)    │
                                            │   Asignado a: VM 1          │
                                            └──────────────┬──────────────┘
                                                           │
                                    Autorizado por referencia de ID de SG
                                        (TCP 22, 8000, 11434 — Sin 0.0.0.0/0)
                                                           ▼
                                            ┌─────────────────────────────┐
                                            │   SG: sg-slep-backend       │
                                            │   (sg-0ac6454fab8d21962)    │
                                            │   Asignado a: VM 2          │
                                            │   Outbound: Vacío (Cerrado) │
                                            └─────────────────────────────┘
```

### 4.2 Matriz de Reglas de Security Groups (AWS — Stateful)

| Security Group               | Dirección | Tipo / Protocolo  | Puerto          | Origen / Destino                           | Justificación Técnica                                                                                        |
| :--------------------------- | :-------- | :---------------- | :-------------- | :----------------------------------------- | :----------------------------------------------------------------------------------------------------------- |
| **`sg-slep-gateway`** (VM 1) | Inbound   | HTTP / TCP        | `80`            | `0.0.0.0/0`                                | Punto de entrada público para redirección `301` hacia HTTPS y validación ACME.                               |
| **`sg-slep-gateway`** (VM 1) | Inbound   | HTTPS / TCP       | `443`           | `0.0.0.0/0`                                | Único puerto de aplicación cifrado expuesto a usuarios finales.                                              |
| **`sg-slep-gateway`** (VM 1) | Inbound   | SSH / TCP         | `22`            | `181.163.210.1/32`                         | Administración remota restringida exclusivamente a la IP pública del equipo administrador.                   |
| **`sg-slep-gateway`** (VM 1) | Outbound  | Todo el tráfico   | Todos           | `0.0.0.0/0`                                | Permite actualizaciones de seguridad del SO, renovación Let's Encrypt y salto interno hacia VM 2.            |
| **`sg-slep-backend`** (VM 2) | Inbound   | SSH / TCP         | `22`            | `sg-08893f36c96010ce6` (`sg-slep-gateway`) | Encadenamiento de Security Groups: permite administración únicamente desde VM 1.                             |
| **`sg-slep-backend`** (VM 2) | Inbound   | TCP Personalizado | `8000`, `11434` | `sg-08893f36c96010ce6` (`sg-slep-gateway`) | Permite comunicación interna de APIs/IA solo desde el grupo del gateway; cero acceso directo desde Internet. |
| **`sg-slep-backend`** (VM 2) | Outbound  | —                 | —               | _Ninguna regla_                            | Bloqueo estricto de tráfico saliente en la instancia privada tras concluir su configuración.                 |

### 4.3 Firewall de Host (UFW) y Coherencia con Docker (DOCKER-USER)

En ambos nodos se ejecutó `scripts/security/configure_firewall.sh` configurando política estricta `default deny incoming` y `default allow outgoing`:

- **En VM 1 (10.0.50.244):** UFW permite únicamente `22/tcp` desde `181.163.210.1` y `10.0.60.240`, `80/tcp` y `443/tcp` hacia el gateway, y `3306/tcp` restringido exclusivamente a `10.0.60.240`.
- **En VM 2 (10.0.60.240):** UFW permite únicamente `22/tcp` desde `10.0.50.244` y `80/443` desde la subred interna `10.0.0.0/16`.
- **Control sobre Docker (iptables / DOCKER-USER):** Dado que Docker inserta reglas DNAT en iptables antes de la cadena INPUT de UFW, en docker-compose.yml se eliminaron todos los mapeos ports: de los servicios internos (MySQL, Portainer, Ollama y las 3 APIs). De este modo, el kernel solo enruta tráfico externo hacia los puertos 80 y 443 de slep-gateway, verificado en docs/evidencia/despues/docker_redes_iptables_vm1_despues.txt.

---

## 5. Evidencia Comparativa Antes vs. Después y Prueba de Carga (Parte E)

Todas las evidencias recolectadas con marca de tiempo UTC se encuentran almacenadas en `docs/evidencia/antes/` y `docs/evidencia/despues/`:

| Criterio Evaluado                     | Estado Línea Base (antes/)                                                                     | Estado Endurecido (despues/)                                                                                              | Archivos de Evidencia en Repositorio                                                                                |
| :------------------------------------ | :--------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------------------------------ |
| **Segmentación VPC e IPs**            | Ambas VMs en VPC por defecto (`172.31.x.x`) con IP pública (`54.91.35.84` y `54.147.175.249`). | VPC dedicada (`10.0.0.0/16`); `vm-privada-slep-u3` (`10.0.60.240`) sin IPv4 pública (`-`).                                | `vm-principal-información.png` $\rightarrow$ `vm_principal_detalles_despues.png`, `vm_privada_detalles_despues.png` |
| **Security Groups AWS**               | Grupos genéricos `launch-wizard` con `22/TCP` abierto a `0.0.0.0/0`.                           | `sg-slep-gateway` con SSH acotado a `/32` y `sg-slep-backend` encadenado por ID de SG.                                    | `vm-principal-seguridad.png` $\rightarrow$ `sg_gateway_inbound_despues.png`, `sg_backend_encadenado_despues.png`    |
| **Escaneo Nmap Externo**              | Exposición directa de puertos adicionales de administración/servicios en Internet.             | Externamente solo responden `22/tcp` (filtrado por IP), `80/tcp` y `443/tcp`.                                             | `nmap_vm1_antes.txt` $\rightarrow$ `nmap_externo_vm1_despues.txt`                                                   |
| **Escaneo Nmap Interno**              | Comunicación sin restricciones entre instancias.                                               | Escaneo desde VM 1 (`10.0.50.244`) hacia VM 2 (`10.0.60.240`) muestra solo `22/tcp` abierto.                              | `nmap_vm2_antes.txt` $\rightarrow$ `nmap_interno_vm1_a_vm2_despues.txt`                                             |
| **Auditoría OS (`Lynis`)**            | _Hardening Index:_ **64** en ambos nodos (sin Fail2ban, banners ni hardening sysctl/SSH).      | _Hardening Index:_ **78** (+14 puntos tras hardening de host; `73` con servicios/Certbot instalados).                     | `lynis_vm1_antes.txt` $\rightarrow$ `lynis_vm1_despues.txt`                                                         |
| **SSH y Fail2ban**                    | `PermitRootLogin prohibit-password`, sin `MaxAuthTries` ni protección contra fuerza bruta.     | `PermitRootLogin no`, `PasswordAuthentication no`, `MaxAuthTries 3` y `Fail2ban` activo (`jail sshd`).                    | `sshd_vm1_antes.txt` $\rightarrow$ `sshd_vm1_despues.txt`, `fail2ban_vm1_despues.txt`                               |
| **HTTPS / TLS y Cabeceras**           | Servicio en texto plano HTTP (`80`), sin certificado ni cabeceras OWASP.                       | Redirección `301`, certificado **Let's Encrypt** (`slep-libertadores-u3.duckdns.org`), bloqueo TLS 1.1 y cabeceras OWASP. | `headers_https_vm1_despues.txt`, `tls_verificacion_despues.txt`                                                     |
| **Contenedores (`Docker` / `Trivy`)** | Puertos internos publicados en `0.0.0.0` e imágenes sin actualizar.                            | Solo `80/443` publicados en `slep-gateway`, usuarios no-root, Alpine 3.23 actualizado y escaneo Trivy.                    | `docker_ps_vm1_antes.txt` $\rightarrow$ `docker_ps_vm1_despues.txt`, `trivy_gateway_despues.txt`                    |
| **Respaldos y Secretos**              | Respaldos sin cifrar y `.env` sin rotación criptográfica automatizada.                         | Respaldo cifrado **AES-256-CBC + PBKDF2 + SHA-256** e historial Git libre de secretos.                                    | `git_historial_secretos_despues.txt`                                                                                |

### 5.1 Prueba de Carga Controlada y Mitigación (Bono Opcional +5%)

Para validar la resiliencia del gateway perimetral sin realizar ataques de denegación de servicio sobre infraestructura compartida, se ejecutó una ráfaga controlada de 30 peticiones HTTP consecutivas desde un cliente externo hacia `https://slep-libertadores-u3.duckdns.org/api/health` (`docs/evidencia/despues/prueba_carga_rate_limit_despues.txt`). El proxy inverso respondió con **HTTP 200** dentro del umbral normal (`limit_req zone=api_limit rate=20r/s burst=20`) y activó automáticamente el mecanismo de limitación de tasa devolviendo **`HTTP 429 (Too Many Requests)`** al superar la ráfaga permitida, complementado por los timeouts estrictos (`client_header_timeout 10s`, `client_body_timeout 10s` y `limit_conn conn_limit 30`) configurados en `gateway.conf`.

---

## 6. Modelo de Responsabilidad Compartida en AWS

| Capa de Seguridad        | Responsable       | Distribución de Controles en la Arquitectura SLEP                                                                                                                                                                                                                                                                      |
| :----------------------- | :---------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Seguridad DE la Nube** | **AWS**           | Seguridad física de los centros de datos en `us-east-1`, mantenimiento del hardware de cómputo/red, aislamiento del hipervisor Nitro/EC2 y aislamiento lógico entre VPCs de distintos clientes.                                                                                                                        |
| **Seguridad EN la Nube** | **Equipo (SLEP)** | Diseño de subredes pública/privada y tablas de rutas, reglas de Security Groups, hardening del SO Ubuntu 24.04 (`SSH`, `Fail2ban`, `sysctl`, `UFW`), construcción segura de imágenes Docker, configuración TLS 1.2/1.3 (Let's Encrypt), cabeceras OWASP, cifrado AES-256 de respaldos y control RBAC de la aplicación. |

---

## 7. Limitaciones, Riesgos Residuales y Mejoras Futuras

1. **Restricciones propias de AWS Academy Learner Lab:**
   - La cuenta universitaria bloquea la creación de usuarios, roles o políticas IAM personalizados (`iam:CreateRole`), así como el acceso a **AWS Budgets** y la creación de buckets/políticas KMS personalizadas. Por esta razón, no se asociaron roles IAM propios ni se integró AWS Secrets Manager/S3 mediante políticas IAM personalizadas, mitigándolo con gestión local de secretos en `.env` (`chmod 600`) y respaldos cifrados con **AES-256-CBC** en el host.
2. **Volúmenes EBS raíz sin cifrar (`Cifrado: No`) — Riesgo Residual Mitigado:**
   - Los volúmenes EBS raíz de ambas instancias (`vol-0d3beed08d63b8377` de 20 GiB en VM 1 y `vol-05015c1de5bd9e72c` de 30 GiB en VM 2, se encuentran en estado sin cifrar heredado de la AMI base de Ubuntu de la línea base para evitar recrear destructivamente los discos tras las auditorías. Este riesgo residual se mitiga mediante el cifrado fuerte en reposo de los respaldos de la base de datos con AES-256-CBC + PBKDF2 (`backup_db.sh`).
   - El cifrado TLS termina en `slep-gateway`, viajando el tráfico hacia los microservicios Laravel y MySQL sin cifrar dentro de las redes bridge privadas (`slep-internal` y `slep-data`). Se acepta como riesgo residual dado el aislamiento de red dentro de un mismo host endurecido y sin puertos publicados al exterior.
3. **Vulnerabilidades de dependencias de terceros (`Trivy`):**
   - Las imágenes base fueron actualizadas con `apk upgrade --no-cache` sobre Alpine 3.23 (`trivy_gateway_despues.txt` y `trivy_servicios_despues.txt`). Cualquier vulnerabilidad remanente en bibliotecas de terceros sin parche oficial _upstream_ se mantiene documentada como riesgo aceptado.

---

## 8. Guía de Reproducibilidad y Despliegue

Para reproducir íntegramente el entorno endurecido en un nodo Ubuntu 24.04 LTS limpio:

```bash
# 1. Clonar el repositorio y configurar variables de entorno
git clone https://github.com/BjnArancibia/Proyecto-SLEP-Los-Libertadores.git ~/slep-u3
cd ~/slep-u3

# (Editar .env con credenciales seguras y BACKUP_ENCRYPTION_PASSPHRASE)
cp .env.example .env && chmod 600 .env

# 2. Aplicar hardening del sistema operativo, SSH, Fail2ban y sysctl
sudo ./scripts/security/harden_host.sh --ssh-port 22

# 3. Configurar firewall UFW (default-deny) restringido a la IP administrativa
sudo ./scripts/security/configure_firewall.sh \
  --role vm1 \
  --peer-ip 10.0.60.240 \
  --admin-ip <TU_IP_PUBLICA>/32 \
  --vpc-cidr 10.0.0.0/16 \
  --ssh-port 22

# 4. Emitir certificado TLS válido con Let's Encrypt y programar renovación automática
sudo ./scripts/security/setup_tls.sh \
  --mode letsencrypt \
  --domain slep-libertadores-u3.duckdns.org \
  --email <TU_CORREO>

# 5. Construir imágenes endurecidas y desplegar los 8 servicios en 3 redes aisladas
./scripts/deploy/deploy.sh

# 6. Ejecutar respaldo cifrado AES-256 y recolectar evidencia de auditoría
sudo ./scripts/backup/backup_db.sh
sudo ./scripts/security/collect_evidence_after.sh vm1
```
