# 0022. Proxy variables, host CAs and a config folder for the engine

- Status: Accepted (owner, 2026-12-14)
- Date: 2026-12-10

## Context
The engine's environment was fixed in the spec, and `/etc/containers` lives on the image root under a memory overlay, so an edit there is lost at the next engine start. Behind a corporate proxy or a TLS-inspecting gateway pulls failed, and mirrors, registry CAs and `policy.json` could not be set (parity audit 2026-12-08, row 7). Linux Podman reads the proxy variables of its environment, `/etc/containers` and the system trust store, and passes the proxy variables into containers by default (`http_proxy = true` in containers.conf).

## Decision
- **Proxy variables.** At every start the launcher reads `HTTP_PROXY`, `HTTPS_PROXY`, `FTP_PROXY` and `NO_PROXY` from its own environment (the uppercase name wins over the lowercase one, as in Go) and puts each set variable into the engine's environment in both cases, because curl reads only the lowercase names. When no proxy is set, nothing is added. `NO_PROXY` gets the engine-internal names appended: `localhost,127.0.0.1,::1,10.0.2.2,10.0.2.15,host.containers.internal,gateway.containers.internal`. Unix sockets are never dialled through a proxy and need no entry; Podman's port-forward client already ignores proxies. Nothing is persisted apart from the spec, so an auto-start from a process without the variables gives an engine without a proxy; users set them in their user environment.
- **Containers.** Podman's default stays: containers created by the podman client and `podman build` `RUN` steps get the engine's proxy variables (Podman applies `http_proxy` on the server, from the engine's environment). Docker clients do not ask for it over the compat API; they pass the proxies of `~/.docker/config.json` themselves, as with Docker.
- **Config folder.** `<data>/config/` (the instance's data folder) is created at every start and mounted read-only at `/run/podman-portable/config`. Before `podman system service`, `/usr/local/bin/podman-portable-config` in the engine:
  - copies `config/containers/**` over `/etc/containers`: a file replaces the image's file at the same path, new files are added, nothing is deleted;
  - renames `certs.d/<host>_<port>` to `<host>:<port>` (NTFS cannot hold `:`; registry host names cannot contain `_`, so the mapping is unambiguous);
  - appends `config/ca/*.crt` and `*.pem` to the engine's TLS bundle.
- **Host CAs.** At every start the launcher exports the host's trusted roots (Windows: the user's ROOT store, which includes the machine's; Linux: the system bundle) to `<data>/bundle/ca/host.pem`, mounted read-only and appended to the same bundle. The bundle is a union: the image's roots stay.
- A proxy on the host's loopback is not reachable (the NAT keeps host loopback off); the launcher warns and changes nothing.

## Consequences
- Pulls work behind a proxy and a TLS-inspecting CA that the host trusts, and mirrors, registry CAs, `policy.json` and containers.conf drop-ins survive restarts. A change applies at the next engine start.
- A user file can replace any image file under `/etc/containers`, including `99-podman-portable.conf` and `storage.conf`; that can break the engine, as editing `/etc/containers` on Linux can.
- Proxy credentials land in `bundle/config.json` in the data folder and in containers' environment (`inspect`), as on Linux Podman.
- Not covered: the Windows system proxy (WinINet/WinHTTP, PAC files) and loopback proxies such as px or cntlm on `127.0.0.1`; CIDR entries in `NO_PROXY` are ignored by many tools. The CI jobs `proxy` (Windows) and `proxy-linux` check, behind a firewall that blocks direct web access: pulls through an intercepting proxy, push and pull with a `certs.d` CA, a mirror, the proxy in containers and builds, a restart, and published ports. The host-store import is tested only on Windows and the `ca/` folder only on Linux; `policy.json`, containers.conf drop-ins and the loopback warning are not tested.
