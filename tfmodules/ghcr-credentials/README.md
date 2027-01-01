# GHCR credentials

Syncs the shared GitHub Container Registry credentials from Vault into a namespace, as a Secret for `imagePullSecrets`,
so the app there can pull private images. Call it once per namespace.
