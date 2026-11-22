# Build Blurt for local use

Run `scripts/bundle.sh` with the macOS Command Line Tools to build and sign
`dist/Blurt.app`. Open the app from Finder. If a valid Blurt Dev identity
is available, the script uses that identity. Otherwise it signs ad hoc.

To use the same signing identity across rebuilds, run
`scripts/make-dev-cert.sh` once from your Mac login session. Keychain Access
may ask you to unlock the login keychain or approve access to the signing key.
Build the app again, then grant its permissions in System Settings. Keep the
certificate and private key in your login keychain for later builds.
