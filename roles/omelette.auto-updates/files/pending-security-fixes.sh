#!/usr/bin/env bash
# Lists the security advisories that are installed but won't take effect until the next reboot: the ones behind
# the NodeNeedsRestarting alert. Run with sudo.
#
# The packages come from `needs-restarting -r`, so this agrees with the alert. For the kernel, an advisory is pending
# if it's for a newer kernel than the one running. For anything else (glibc, systemd, ...), it's pending if the
# package version it names was installed since boot; an advisory for a version that has since been replaced by
# another update is missed, but the advisory for the newer version is still listed.

set -euo pipefail

if [ "$(id -u)" -ne 0 ] ; then
  echo "usage: sudo $0" >&2
  exit 1
fi

# `needs-restarting -r` exits 1 when a reboot is needed and lists the packages as "  * name"
packages=$(needs-restarting -r 2>/dev/null | sed -n 's/^  \* //p' || true)
if [ -z "$packages" ] ; then
  echo "No reboot needed."
  exit 0
fi

boot=$(date -d "$(uptime -s)" +%s)
running_kernel=$(uname -r)

newer_than_running_kernel() {
  [ "$1" != "$running_kernel" ] && [ "$(printf '%s\n%s\n' "$running_kernel" "$1" | sort -V | tail -1)" = "$1" ]
}

severity_rank() {
  case $1 in
    Critical*) echo 1 ;;
    Important*) echo 2 ;;
    Moderate*) echo 3 ;;
    Low*) echo 4 ;;
    *) echo 5 ;;
  esac
}

echo "Packages waiting for a reboot: $(tr '\n' ' ' <<<"$packages")"
echo

# `dnf updateinfo list` ignores package names given to it, so filter on the package name ourselves
all_advisories=$(dnf -q updateinfo list --installed --security 2>/dev/null)

advisories=$(for package in $packages ; do
  # The kernel's advisories are listed against each subpackage; kernel-core stands for them all
  [ "$package" = kernel ] && name=kernel-core || name=$package
  # Only this package, not e.g. glibc-common: the name is followed by the version (or epoch)
  { grep -E "^[^ ]+ +[^ ]+ +${name}-[0-9]" <<<"$all_advisories" || true ; } | while read -r id severity nevra ; do
    if [ "$package" = kernel ] ; then
      newer_than_running_kernel "${nevra#kernel-core-}" || continue
    else
      installed=$(rpm -q --qf '%{INSTALLTIME}' "$nevra" 2>/dev/null) || continue
      [ "$installed" -gt "$boot" ] || continue
    fi
    echo "$(severity_rank "$severity") $id $severity $nevra"
  done
done | sort -u -k2,2 | sort -n -k1,1 | cut -d' ' -f2- | column -t)

if [ -z "$advisories" ] ; then
  echo "No security advisories: the updates waiting for a reboot are bug fixes only."
else
  echo "$advisories"
  echo
  echo "For the CVEs in an advisory: dnf updateinfo info <advisory>"
fi
