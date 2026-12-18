# Gaps found in the CeeSafe repos

Gaps met while writing this MySQL/MariaDB client for the CeeSafe port of Laravel, to fix later. Each says where it
is, what the client needs it for, and how it was worked around here, if it was.

Checked against: ceesafec 0.95.107, ceetls 972652b.

Kinds: **blocker** (a feature can't be written until it's fixed), **workaround** (written another way, worse than it
should be), **papercut** (small friction), **docs** (the repo says something that isn't so).

## TLS and cryptography (CeeSafe/ceetls)

| Gap | Kind | The client needs it for | Here |
|---|---|---|---|
| `RsaPublicKey` can only verify signatures: its public operation (`publicOperation`) is private, and there is no RSA encryption, OAEP or otherwise. | workaround | `caching_sha2_password` and `sha256_password` without TLS: the password goes to the server encrypted with RSA-OAEP (SHA-1, MGF1-SHA-1) to its public key. | `src/auth.cee` has its own `RsaKey` (SubjectPublicKeyInfo and PKCS#1 PEM, Base64 and DER read by hand) and OAEP on std's `Montgomery`, about 300 lines. A public `RsaPublicKey.encryptOaep(hash, message, seed)` and a PEM reader would replace them. |
| `Ed25519PrivateKey` signs only from a 32-byte seed (`fromSeed`); a key can't be made from an expanded secret (the clamped scalar and the prefix). | blocker | MariaDB's `client_ed25519`, whose key is SHA-512 of the password used as that expanded secret, not a seed. | Not supported: such accounts fail with `UnsupportedAuthentication`. The live tests check that refusal. |

## Language, std and tools (CeeSafe/CeeSafe)

| Gap | Kind | The client needs it for | Here |
|---|---|---|---|
| No Base64 in std (CeeSafeLibs' `encoding` has one). | papercut | Reading the server's public key in PEM. | A 40-line decoder in `src/auth.cee`, rather than a dependency for it. |
| `String.appendAscii` (a byte as a character) is still missing in 0.95.107 (on the branch `claude/laravel-gaps-std-adrs`, ADR 0391). | papercut | Building normalised URL keys and server messages byte by byte. | `appendChar(b as u32)`, with its own error to check. |
| `ceesafec build` takes no `--jobs`, though `ceesafec test` does. | papercut | Building the example beside another agent's builds on a shared 4-core machine. | Built without it. |
| A `StringView` can't be a field without a region parameter, nor the target of a `borrow mut` parameter (a reference to a reference, N0246). | papercut | Test helpers that record "what went wrong" as a fixed message from inside an async scope. | The messages go into a `String`. |
