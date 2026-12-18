#!/bin/sh
# Starts the MariaDB the live tests expect, as the unprivileged `mysql` user, on 127.0.0.1 only, with its data, socket,
# logs and certificates under $MYSQL_TEST_DIR (default /tmp/mysqlclient-test). Then:
#
#   MYSQL_TEST_PORT=33306 MYSQL_TEST_CA=/tmp/mysqlclient-test/certs/ca.pem ceesafec test
#
# Users (database ceetest):
#   cee / cee_test_pw        mysql_native_password
#   nopw / (none)            mysql_native_password with no password
#   tlsonly / tls_pw         mysql_native_password, REQUIRE SSL
#   eduser / ed_pw           client_ed25519, which this client refuses as unsupported
#
# TLS uses a CA and a server certificate made here with openssl (SAN localhost and 127.0.0.1).
# Stop it with tests/stop-mariadb.sh.
set -eu
dir=${MYSQL_TEST_DIR:-/tmp/mysqlclient-test}
port=${MYSQL_TEST_PORT:-33306}

if [ -f "$dir/mariadbd.pid" ] && kill -0 "$(cat "$dir/mariadbd.pid")" 2>/dev/null; then
    echo "already running: $dir" >&2
    exit 1
fi
rm -rf "$dir"
mkdir -p "$dir/data" "$dir/certs"

# Certificates: a CA, and a server certificate it signs.
cd "$dir/certs"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=mysqlclient test CA" \
    -keyout ca.key -out ca.pem 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=localhost" -keyout server.key -out server.csr 2>/dev/null
printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n' > ext.cnf
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -extfile ext.cnf \
    -out server.pem 2>/dev/null
cd - >/dev/null

chown -R mysql:mysql "$dir"
chmod 700 "$dir"

runuser -u mysql -- mariadb-install-db --no-defaults --datadir="$dir/data" --skip-test-db \
    --auth-root-authentication-method=socket >"$dir/install.log" 2>&1

runuser -u mysql -- mariadbd --no-defaults --datadir="$dir/data" --port="$port" --bind-address=127.0.0.1 \
    --socket="$dir/mariadbd.sock" --pid-file="$dir/mariadbd.pid" --log-error="$dir/error.log" \
    --skip-name-resolve --ssl-ca="$dir/certs/ca.pem" --ssl-cert="$dir/certs/server.pem" \
    --ssl-key="$dir/certs/server.key" --max-allowed-packet=64M --innodb-buffer-pool-size=64M \
    --plugin-load-add=auth_ed25519 >/dev/null 2>&1 &

for i in $(seq 1 60); do
    if mariadb --no-defaults --socket="$dir/mariadbd.sock" -u root -e "SELECT 1" >/dev/null 2>&1; then
        break
    fi
    sleep 1
done

mariadb --no-defaults --socket="$dir/mariadbd.sock" -u root <<'SQL'
DELETE FROM mysql.global_priv WHERE User = '';
FLUSH PRIVILEGES;
CREATE DATABASE ceetest CHARACTER SET utf8mb4;
CREATE USER 'cee'@'127.0.0.1' IDENTIFIED BY 'cee_test_pw';
GRANT ALL ON ceetest.* TO 'cee'@'127.0.0.1';
GRANT PROCESS, CONNECTION ADMIN ON *.* TO 'cee'@'127.0.0.1';
CREATE USER 'nopw'@'127.0.0.1';
GRANT SELECT ON ceetest.* TO 'nopw'@'127.0.0.1';
CREATE USER 'tlsonly'@'127.0.0.1' IDENTIFIED BY 'tls_pw' REQUIRE SSL;
GRANT SELECT ON ceetest.* TO 'tlsonly'@'127.0.0.1';
CREATE USER 'eduser'@'127.0.0.1' IDENTIFIED VIA ed25519 USING PASSWORD('ed_pw');
GRANT SELECT ON ceetest.* TO 'eduser'@'127.0.0.1';
SQL
echo "MariaDB $(mariadb --no-defaults --socket="$dir/mariadbd.sock" -u root -N -e 'SELECT VERSION()') on 127.0.0.1:$port"
