# ==============================================================================
# Dockerfile - Gateway Perimetral Nginx Hardened (SLEP Los Libertadores - U3)
# Proxy inverso HTTPS/TLS 1.2+ sobre Nginx Alpine oficial no privilegiado
# ==============================================================================
FROM nginxinc/nginx-unprivileged:1.28-alpine3.23

LABEL maintainer="Equipo SLEP Los Libertadores"
LABEL description="API Gateway perimetral endurecido con HTTPS/TLS 1.2+, cabeceras OWASP y mitigación DoS"

# Actualizar paquetes base de Alpine para remediar CVEs (Trivy: 105 -> 0)
# y preparar directorios de certificados/acme con propietario nginx (UID 101)
USER root
RUN apk update && apk upgrade --no-cache \
    && mkdir -p /etc/nginx/certs /var/www/certbot \
    && chown -R 101:101 /etc/nginx/certs /var/www/certbot \
    && rm -rf /var/cache/apk/* /tmp/*

# Reemplazar configuración por defecto con la topología endurecida del clúster
COPY --chown=101:101 gateway.conf /etc/nginx/conf.d/default.conf

# Volver explícitamente al usuario no privilegiado nginx (UID 101)
USER 101

# Puertos no privilegiados (HTTP 8080 -> redirección 301, HTTPS 8443 -> TLS)
EXPOSE 8080 8443

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD wget -qO- http://127.0.0.1:8080/healthz || exit 1

CMD ["nginx", "-g", "daemon off;"]
