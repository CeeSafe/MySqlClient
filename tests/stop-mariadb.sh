#!/bin/sh
# Stops the MariaDB that setup-mariadb.sh started, and removes its directory.
set -eu
dir=${MYSQL_TEST_DIR:-/tmp/mysqlclient-test}
if [ -f "$dir/mariadbd.pid" ]; then
    pid=$(cat "$dir/mariadbd.pid")
    kill "$pid" 2>/dev/null || true
    for i in $(seq 1 30); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
    done
fi
rm -rf "$dir"
