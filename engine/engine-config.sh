#!/bin/sh
# Applies the user's config folder and the host's CA certificates inside the engine before Podman starts (ADR 0022).
# The launcher mounts <data>/config at /run/podman-portable/config and <data>/bundle/ca at /run/podman-portable/host-ca,
# both read-only. /etc/containers is on the engine's memory overlay, so this runs at every start.
# Errors are logged and never stop the engine from starting.
cfg=/run/podman-portable/config
hostca=/run/podman-portable/host-ca
files=0 cas=0 err=""

if [ -d "$cfg/containers" ]; then
  files=$(find "$cfg/containers" -type f | wc -l)
  # Same relative path replaces the image's file, new files are added, nothing is deleted.
  out=$(cp -rT --no-preserve=mode,ownership "$cfg/containers" /etc/containers 2>&1) || err="$err copy: $out;"
fi

# NTFS cannot hold ':' in a name, so users write certs.d/<host>_<port>; host names cannot contain '_', so the split is unambiguous.
for d in /etc/containers/certs.d/*_[0-9]*; do
  [ -d "$d" ] || continue
  b=${d##*/}
  port=${b##*_}
  host=${b%_*}
  case $port in '' | *[!0-9]*) continue ;; esac
  [ -n "$host" ] || continue
  rm -rf "/etc/containers/certs.d/$host:$port"
  mv "$d" "/etc/containers/certs.d/$host:$port" || err="$err rename $b;"
done

# Union with the image's roots: Go, curl and git in the engine read this bundle.
bundle=$(readlink -f /etc/pki/tls/certs/ca-bundle.crt)
for f in "$hostca"/*.pem "$cfg"/ca/*.crt "$cfg"/ca/*.pem; do
  [ -f "$f" ] && [ -s "$f" ] || continue
  if { echo; cat "$f"; } >>"$bundle" 2>/dev/null; then
    cas=$((cas + 1))
  else
    err="$err append ${f##*/};"
  fi
done

echo "podman-portable-config: $files config files merged, $cas CA files appended${err:+, errors:$err}" >&2
exit 0
