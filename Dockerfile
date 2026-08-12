FROM debian:trixie

ENV DEBIAN_FRONTEND=noninteractive

# Instalar dependencias necesarias para Koha
RUN apt-get update && \
    apt-get install -y apt-transport-https ca-certificates curl sudo gnupg mariadb-client xmlstarlet

# Añadir la clave GPG de Koha y configurar el repositorio
RUN mkdir -p --mode=0755 /etc/apt/keyrings && \
    curl -fsSL https://debian.koha-community.org/koha/gpg.asc -o /etc/apt/keyrings/koha.asc

RUN echo "Types: deb\nURIs: https://debian.koha-community.org/koha/\nSuites: 26.05\nComponents: main\nSigned-By: /etc/apt/keyrings/koha.asc" > /etc/apt/sources.list.d/koha.sources

RUN apt-get update && apt-get install -y koha-common

RUN koha-translate --install es-ES

RUN a2enmod rewrite cgi headers proxy_http

# Incluir el script para la configuración inicial y separación de la base de datos
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

EXPOSE 80 8081

ENTRYPOINT ["/entrypoint.sh"]
