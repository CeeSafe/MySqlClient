# mysql

An async MySQL and MariaDB client for CeeSafe, speaking the client/server protocol directly: no libmysqlclient, no
C library at all. TLS is [ceetls](https://github.com/CeeSafe/ceetls), and the hashes and RSA come from CeeSafe's own
std. It is written for the CeeSafe port of Laravel, whose `mysql` driver it is, and its API follows
[PostgresClient](https://github.com/CeeSafe/PostgresClient)'s.

```ceesafe
import mysql.MySqlConfig;
import mysql.MySqlConnection;
import mysql.MySqlParams;
import mysql.MySqlPool;

let config = MySqlConfig.parse("mysql://shop:secret@db.internal:3306/shop?ssl-mode=VERIFY_IDENTITY")?;
var db = await MySqlConnection.connect(config)?;

var params = MySqlParams.create();
params.text("alice@example.org")?;
params.int64(10)?;
let rows = await db.query("SELECT id, total, placed_at FROM orders WHERE email = ? ORDER BY id DESC LIMIT ?", params)?;
for (r in 0..rows.rowCount()) {
    let id = rows.uint64(r, 0)!;
    let total = rows.decimalNamed(r, "total");     // exact text, "12.50"; null for SQL NULL
    let placed = rows.dateTime(r, 2);              // a MySqlDateTime
}

params.clear();
params.text("alice@example.org")?;
let outcome = await db.execute("INSERT INTO customers (email) VALUES (?) ON DUPLICATE KEY UPDATE seen = NOW()", params)?;
let id = outcome.lastInsertId;                     // and outcome.affectedRows, outcome.warnings

await db.begin()?;
let _ = await db.batch("UPDATE stock SET n = n - 1 WHERE sku = 'x'; INSERT INTO moves (sku) VALUES ('x')")?;
await db.commit()?;
```

## What it does

- **Connecting.**
  - `MySqlConfig.parse` reads URLs: `mysql://user:pass@host:port/db?ssl-mode=…` (or `mariadb://`), with the user and
    password percent-decoded and IPv6 hosts in brackets. Query keys are taken in any case, with or without `-` and
    `_`: `ssl-mode`, `collation`, `charset` (utf8mb4 only), `connect-timeout` (seconds), `statement-cache`,
    `get-server-public-key`, `enable-cleartext-plugin`, `found-rows`, `multi-statements` and `program-name`. Unknown
    keys are ignored; a bad value is `MySqlError.Config`.
  - `MySqlConfig.create(host, user, password, database)` builds one directly, and setters change the rest.
  - `connect` tries every address a host name resolves to, in order, all within the connect timeout (10 s by
    default). Build one `MySqlConfig` and share it: it holds the loaded TLS configuration.
  - The session is utf8mb4 (`utf8mb4_general_ci`, which MySQL 5.7, 8 and MariaDB all know). `collation=…` picks
    another with `SET NAMES` after the login.
  - Connection attributes: `_client_name`, `_client_version` and, when set, `program_name`.
- **TLS.** `ssl-mode` follows MySQL's `--ssl-mode` (libpq's names work too):
  - `DISABLED`; `PREFERRED` (the default) and `REQUIRED`, which don't check the server's certificate;
    `VERIFY_CA`, which checks the chain; `VERIFY_IDENTITY`, which checks the chain and the host name.
  - `useTls(mode, tlsConfig)` takes a private CA (`trustPem`), a client certificate or `minVersion`.
  - TLS starts with the SSL request, before any credential is sent. Bytes the server sends before the TLS handshake
    are refused, so nothing a man in the middle injects is read as protected data.
- **Authentication.**
  - `mysql_native_password` and `caching_sha2_password` (MySQL 8's default): the scrambles, and an account with no
    password.
  - `caching_sha2_password`'s full authentication (an account not yet in the server's cache) sends the password
    only in TLS, or encrypted with RSA-OAEP to the server's public key: configured with `serverPublicKey(pem)`, or
    fetched from the server when `get-server-public-key=true` says that is acceptable. Otherwise the login fails
    with `InsecureAuthentication` and the password is never sent. The RSA code is this package's own (on std's
    Montgomery arithmetic), since ceetls has RSA verification only.
  - `sha256_password`, in the same ways.
  - `mysql_clear_password` only in TLS and only with `enable-cleartext-plugin=true`.
  - Auth switches: the server's default plugin first, then whichever the account needs.
- **Queries.**
  - `query` runs a prepared statement (COM_STMT_PREPARE/EXECUTE) and gives its rows; `queryAll` gives every result
    set, as a `CALL` returns them; `execute` gives the outcome (affected rows, last insert id, warnings).
  - Values travel apart from the SQL, each `?` bound in the binary protocol with its type, never spliced into it:
    `int64`, `uint64`, `int32`, `float64`, `float32`, `bool`, `text`, `bytes`, `decimal` (exact text), `json`,
    `date`, `dateTime`, `timestamp`, `time` and `sqlNull`.
  - `simpleQuery` and `simpleQueryAll` run text queries (COM_QUERY), one or several `;`-separated statements;
    `batch` runs a script for its effect and gives the last outcome.
  - Prepared statements are cached per connection by their SQL, the 128 most recently used, and the least recently
    used is closed past that; `statement-cache=0` closes each after it runs. A statement the server forgot (1243,
    1615) is prepared again on its next run.
- **Results.**
  - `MySqlRows` keeps every row's bytes in one buffer with an offset per value, for text and binary rows alike.
  - Getters by column index (`text`, `bytes`, `decimal`, `json`, `int64`, `uint64`, `int32`, `float64`, `bool`,
    `dateTime`, `time`, `raw`, `isNull`) and by name (`textNamed`, `int64Named`, …, matched exactly first, then
    ignoring ASCII case). Each returns an optional: null for SQL NULL and for a value of another kind.
  - `appendText` writes any value as MySQL's text protocol would, fractional seconds included, so code that wants
    strings needn't care which protocol a result came in.
  - Column metadata: `columnName`, `columnTable`, `columnType` (the `TYPE_…` constants), `columnFlags`,
    `isUnsigned`, `isBinary`, `columnDecimals`.
  - `BIGINT UNSIGNED` is read whole (`uint64`), `DECIMAL` as its exact text, `BIT` as a number.
- **Errors.** `MySqlError` is `Io`, `Tls`, `Timeout`, `Server`, `UnsupportedAuthentication`,
  `InsecureAuthentication`, `TlsRefused`, `Protocol`, `Closed`, `Broken`, `Config`, `Parameters`, `TooLarge` or
  `OutOfMemory`.
  - `Server` holds the ERR packet: `code()` (1062), `sqlState()` (`23000`), `message()`, and `isDuplicateKey()` and
    `isLockFailure()` (deadlock, lock wait timeout). `MySqlErrors.write` gives `ERROR 1062 (23000): …`.
  - After a server error the connection is usable again.
- **Packets** longer than 16 MiB - 1 are split and joined both ways, up to 1 GiB (the server's
  `max_allowed_packet` is usually the lower limit).
- **Transactions and the session.** `begin`, `beginReadOnly`, `commit`, `rollback` and `inTransaction()` (from the
  server's status flags), `ping`, `reset` (COM_RESET_CONNECTION, which also forgets the cached statements),
  `selectDatabase` (COM_INIT_DB), `close` (COM_QUIT), `connectionId()`, `serverVersion()`, `isMariaDb()`, `isTls()`.
  Locking reads are plain SQL: `SELECT … FOR UPDATE`, `… SKIP LOCKED`, `LOCK IN SHARE MODE`.
- **Cancellation.** Every operation can be cancelled or put under `Async.timeout`. A cancelled exchange leaves the
  server's reply unread, so the connection then reports `MySqlError.Broken` (and `isReady()` is false): drop it
  and connect again.
- **Pool.** `MySqlPool.create(config, max)` shares up to `max` connections between every task of a program, on any
  worker of `Async.runWorkers`.
  - `var lease = await pool.acquire()?;` then `lease.connection()`. The lease's drop returns the connection; a task
    waits while all `max` are leased. Connections open on demand.
  - A connection that cannot be reused safely is dropped instead: an operation failed partway or was cancelled, a
    transaction is still open, or it is older than `lifetime` (an hour by default). One idle longer than
    `idleLimit` (5 minutes) is replaced when next taken. `lease.discard()` drops it explicitly.
  - `resetSessions(true)` resets each reused connection (user variables, temporary tables, `SET`s) before handing
    it out, at the cost of a round trip.

## Not supported

- **MariaDB's `client_ed25519` and `parsec` plugins.** `client_ed25519` signs with a key that MariaDB derives from
  the password as Ed25519's expanded secret, and ceetls signs only from a 32-byte seed. Such accounts fail with
  `UnsupportedAuthentication`; give them `mysql_native_password`, or add a signing function to ceetls.
- **`LOAD DATA LOCAL INFILE`.** The client never offers it (CLIENT_LOCAL_FILES), as it would let a server read the
  client's files.
- **Compression**, **Unix sockets and named pipes**, **COM_STMT_SEND_LONG_DATA** (values are sent with the
  statement, up to the packet limit), **server-side cursors** (COM_STMT_FETCH), **query attributes**, **session
  state tracking**, **replication**, **several hosts or failover**, the **X Protocol**, and the
  `authentication_kerberos`, `authentication_ldap_sasl`, PAM dialog, GSSAPI and pre-4.1 password plugins.

## Tests

```sh
ceesafec test                       # unit tests and the scripted-server tests; the live tests pass without running
sudo tests/setup-mariadb.sh         # MariaDB on 127.0.0.1:33306 as the mysql user, TLS on, one user per login kind
MYSQL_TEST_PORT=33306 MYSQL_TEST_CA=/tmp/mysqlclient-test/certs/ca.pem ceesafec test    # everything
sudo tests/stop-mariadb.sh
```

The unit tests cover packet framing (16 MiB splits, an exact multiple's empty last packet, reading in pieces,
sequence numbers), length-encoded integers and strings, both scrambles, the password's obfuscation and RSA-OAEP
against vectors made with Python's `hashlib` and `cryptography` (which decrypts the cipher text), public keys in
both PEM forms, Base64, text and binary row decoding for every type, parameter encoding, dates and times, ERR
packets and URLs.

MariaDB has neither `caching_sha2_password` nor `sha256_password`, so those are tested against a server scripted in
`tests/auth_tests.cee` that plays MySQL's documented exchanges and checks each of the client's answers, decrypting
the RSA-OAEP ones with the test key's private exponent: fast authentication, full authentication with the key
fetched or configured, the refusal to send the password with neither TLS nor a key, an auth switch from
`mysql_native_password`, `sha256_password`, an ERR, and a connect timeout.

What the live tests cover, against MariaDB 10.11:

- **Logins:** a password, no password, `REQUIRE SSL` over TLS, a URL; refusals for a wrong password, an unknown
  user, `REQUIRE SSL` without TLS, `client_ed25519` (unsupported), an untrusted certificate, a database not granted;
  `VERIFY_IDENTITY` and `VERIFY_CA` with the test CA.
- **Values:** every column type each way in both protocols, `BIGINT UNSIGNED`'s maximum, a 40-digit `DECIMAL`,
  fractional seconds, JSON, and a 17 MB `LONGBLOB` (packets split both ways).
- **Outcomes:** affected rows and last insert ids, `ON DUPLICATE KEY UPDATE`, found rows, warnings; server errors
  with their codes and SQL states, and the connection in step after each.
- **Result sets:** several statements in one text query, an error midway, a procedure's sets through a prepared and
  a text `CALL`.
- **Transactions:** commit, rollback, a locking read and another session's lock wait timeout (1205), `SKIP LOCKED`,
  a read-only transaction.
- **Session:** ping, `COM_RESET_CONNECTION`, `COM_INIT_DB`, the connection id, utf8mb4 and a chosen collation.
- **Statement cache:** eviction past its size, with the server's own counts of prepares and closes, and no cache.
- **Cancellation:** a query abandoned by a timeout leaves the connection `Broken`.
- **Pool:** reuse, dropping a connection left in a transaction or discarded, waiting at the limit, resetting
  sessions, and 12 tasks over 4 workers sharing 3 connections.

`examples/query` runs SQL from the command line, as a text query, or prepared when values follow it:
`./out/query "mysql://cee:cee_test_pw@127.0.0.1:33306/ceetest" "SELECT ? + 1, NOW(6)" 41`.

## License

MySqlClient is licensed under the GNU General Public License, version 2 only ([COPYING](COPYING)).
