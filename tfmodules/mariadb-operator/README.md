# MariaDB operator

Installs the [MariaDB operator](https://github.com/mariadb-operator/mariadb-operator) and its CRDs, for apps that use
MariaDB. Called by the platform stack. Its webhook certificate comes from `cluster_issuer`, Vault's CA.

It also makes the `mariadb-restore-test` namespace, with the permissions and network policy that every test made by the
[mariadb-restore-test](../mariadb-restore-test/README.md) module shares.
