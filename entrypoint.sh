#!/bin/bash
set -e

export DEBIAN_FRONTEND=noninteractive

echo "Cleaning up stale PIDs and sockets..."
find /var/run -name "*.pid" -type f -delete || true
find /var/run -name "*.sock" -type s -delete || true

# 1. Eliminar el 000-default
a2dissite 000-default || true
rm -f /etc/apache2/sites-enabled/000-default.conf

# Suprimir la advertencia de FQDN de Apache
if ! grep -q "ServerName localhost" /etc/apache2/apache2.conf; then
    echo "ServerName localhost" >> /etc/apache2/apache2.conf
fi

# Asegurarse de que los módulos requeridos de Apache estén habilitados
a2enmod rewrite cgi headers proxy_http || true

mkdir -p /etc/mysql /etc/koha

# 2. Configurar koha-common.cnf
rm -f /etc/mysql/koha-common.cnf /etc/koha/koha-common.cnf
cat <<EOF > /etc/koha/koha-common.cnf
[client]
host         = $DB_HOST
user         = $DB_USER
password     = $DB_PASS
ssl          = false
EOF
ln -sf /etc/koha/koha-common.cnf /etc/mysql/koha-common.cnf

# 3. Configurar el puerto de la intranet y el host de la base de datos
if [ -f /etc/koha/koha-sites.conf ]; then
    sed -i 's/^INTRAPORT=.*/INTRAPORT="8081"/' /etc/koha/koha-sites.conf
    sed -i "s/^DBHOST=.*/DBHOST=\"$DB_HOST\"/" /etc/koha/koha-sites.conf
fi

# 4. Asegurar que Apache en el puerto 8081
if ! grep -q "Listen 8081" /etc/apache2/ports.conf; then
    echo "Listen 8081" >> /etc/apache2/ports.conf
fi

# 5. Esperar a que MariaDB esté disponible
echo "Checking MariaDB connection..."
until mariadb --defaults-extra-file=/etc/koha/koha-common.cnf -e "SELECT 1;" > /dev/null 2>&1; do
    echo "Waiting for MariaDB to start..."
    sleep 3
done
echo "MariaDB is ready!"

# Iniciar memcached
service memcached start || true

# 6. Crear la instancia de Koha si no existe
if ! koha-list | grep -q "^uv$"; then
    echo "Requesting new Koha instance 'uv'..."

    # Iniciar Apache temporalmente para que koha-create pueda enlazar los hosts virtuales
    service apache2 start || true

    koha-create --request-db uv

    sed -i "s/<hostname>localhost<\/hostname>/<hostname>$DB_HOST<\/hostname>/g" /etc/koha/sites/uv/koha-conf.xml

    echo "Extracting auto-generated credentials..."
    KOHA_USER=$(xmlstarlet sel -t -v '/yazgfs/config/user' /etc/koha/sites/uv/koha-conf.xml)
    KOHA_PASS=$(xmlstarlet sel -t -v '/yazgfs/config/pass' /etc/koha/sites/uv/koha-conf.xml)

    echo "Creating remote database and granting user privileges..."
    mariadb --defaults-extra-file=/etc/koha/koha-common.cnf -e "CREATE DATABASE IF NOT EXISTS koha_uv;"
    mariadb --defaults-extra-file=/etc/koha/koha-common.cnf -e "CREATE USER IF NOT EXISTS '$KOHA_USER'@'%' IDENTIFIED BY '$KOHA_PASS';"
    mariadb --defaults-extra-file=/etc/koha/koha-common.cnf -e "CREATE USER IF NOT EXISTS '$KOHA_USER'@'localhost' IDENTIFIED BY '$KOHA_PASS';"
    mariadb --defaults-extra-file=/etc/koha/koha-common.cnf -e "GRANT ALL PRIVILEGES ON koha_uv.* TO '$KOHA_USER'@'%';"
    mariadb --defaults-extra-file=/etc/koha/koha-common.cnf -e "GRANT ALL PRIVILEGES ON koha_uv.* TO '$KOHA_USER'@'localhost';"
    mariadb --defaults-extra-file=/etc/koha/koha-common.cnf -e "FLUSH PRIVILEGES;"

    echo "Populating Koha database tables..."
    koha-create --populate-db uv

    echo "Enabling instance..."
    koha-enable uv

    # Respaldar la configuración generada de Apache
    if [ -f /etc/apache2/sites-available/uv.conf ]; then
        cp /etc/apache2/sites-available/uv.conf /etc/koha/sites/uv/apache-uv.conf
    fi
fi

# 7. Restaurar el usuario del sistema Linux y SINCRONIZAR PERMISOS
for instance in $(koha-list); do
    user="${instance}-koha"
    home_dir="/var/lib/koha/$instance"

    mkdir -p "$home_dir" "/var/run/koha/$instance" "/var/log/koha/$instance" "/var/lock/koha/$instance" "/var/spool/koha/$instance"

    if ! id -u "$user" >/dev/null 2>&1; then
        echo "Restoring missing system user $user with home $home_dir..."
        addgroup --system "$user" || true
        adduser --system --disabled-login --ingroup "$user" --home "$home_dir" --no-create-home "$user" || true
    fi

    # El UID cambia al recrear el contenedor. Debemos SINCRONIZAR la propiedad de los volúmenes persistentes
    # para que el nuevo usuario pueda leer las contraseñas de la base de datos en koha-conf.xml.
    echo "Syncing file permissions for $user..."
    chown -R "$user:$user" \
        "/etc/koha/sites/$instance" \
        "/var/lib/koha/$instance" \
        "/var/log/koha/$instance" \
        "/var/run/koha/$instance" \
        "/var/lock/koha/$instance" \
        "/var/spool/koha/$instance" 2>/dev/null || true
done

# 8. Restaurar la configuración de Apache si falta
if [ ! -f /etc/apache2/sites-available/uv.conf ] && [ -f /etc/koha/sites/uv/apache-uv.conf ]; then
    echo "Restoring Apache site configuration for uv..."
    cp /etc/koha/sites/uv/apache-uv.conf /etc/apache2/sites-available/uv.conf
fi

# 9. Asegurar que el sitio y los módulos estén habilitados
a2dissite 000-default || true
rm -f /etc/apache2/sites-enabled/000-default.conf
a2ensite uv || true
koha-plack --enable uv || true

# Limpieza final de bloqueos antes de que los demonios se inicien
find /var/run -name "*.pid" -type f -delete || true
find /var/run -name "*.sock" -type s -delete || true

# 10. Iniciar Servicios
service koha-common start || true

# Reiniciar Apache para que elimine las configuraciones predeterminadas y lea uv.conf de forma exclusiva
service apache2 restart || service apache2 start || true

echo "Koha setup complete! Tailing logs..."

# Incluir los registros de error de Apache de Koha
mkdir -p /var/log/koha/uv /var/log/apache2
touch /var/log/koha/uv/plack.log /var/log/koha/uv/intranet-error.log /var/log/koha/uv/opac-error.log /var/log/apache2/error.log

exec tail -F /var/log/koha/uv/plack.log /var/log/koha/uv/intranet-error.log /var/log/koha/uv/opac-error.log /var/log/apache2/error.log
