package main

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
)

type m = map[string]any

// linuxParityFlags make the Sentry honor what Linux honors (ADR 0015): setuid and setgid bits on exec (runsc ignores them by
// default) and CAP_NET_RAW (runsc strips it from every process by default, also from --privileged containers).
var linuxParityFlags = []string{"--allow-suid", "--net-raw"}

var caps = []string{
	"CAP_CHOWN", "CAP_DAC_OVERRIDE", "CAP_DAC_READ_SEARCH", "CAP_FOWNER", "CAP_FSETID", "CAP_KILL", "CAP_SETGID", "CAP_SETUID", "CAP_SETPCAP",
	"CAP_LINUX_IMMUTABLE", "CAP_NET_BIND_SERVICE", "CAP_NET_BROADCAST", "CAP_NET_ADMIN", "CAP_NET_RAW", "CAP_IPC_LOCK", "CAP_IPC_OWNER",
	"CAP_SYS_MODULE", "CAP_SYS_RAWIO", "CAP_SYS_CHROOT", "CAP_SYS_PTRACE", "CAP_SYS_PACCT", "CAP_SYS_ADMIN", "CAP_SYS_BOOT", "CAP_SYS_NICE",
	"CAP_SYS_RESOURCE", "CAP_SYS_TIME", "CAP_SYS_TTY_CONFIG", "CAP_MKNOD", "CAP_LEASE", "CAP_AUDIT_WRITE", "CAP_AUDIT_CONTROL", "CAP_SETFCAP",
	"CAP_MAC_OVERRIDE", "CAP_MAC_ADMIN", "CAP_SYSLOG", "CAP_WAKE_ALARM", "CAP_BLOCK_SUSPEND", "CAP_AUDIT_READ",
	"CAP_PERFMON", "CAP_BPF", "CAP_CHECKPOINT_RESTORE",
}

// engineServiceExec ends the engine's shell: the Podman API service under catatonit, which as the engine's pid 1 reaps the
// processes reparented to it. Podman reaps only its own children (and the helpers its servicereaper is told of), and conmon
// double-forks, so with Podman as pid 1 every container and exec session left a zombie conmon (ADR 0024). engine/build-image.sh
// checks that the image has catatonit.
// DIAGNOSIS ARM (branch exec-hang-nocatatonit, not for merge): Podman as pid 1 again, as before ADR 0024.
const engineServiceExec = "exec podman --log-level=info system service --time=0 unix:///run/podman/podman.sock"

// Paths inside the engine where the launcher's folders are mounted read-only (ADR 0022); engine/engine-config.sh reads them.
const (
	engineConfigDir = "/run/podman-portable/config"
	engineHostCADir = "/run/podman-portable/host-ca"
)

// engineNoProxy are the names the engine and its containers reach directly: 10.0.2.2 is the windows-nat gateway, 10.0.2.15
// the engine itself (winnat GatewayIP, GuestIP).
const engineNoProxy = "localhost,127.0.0.1,::1,10.0.2.2,10.0.2.15,host.containers.internal,gateway.containers.internal"

// proxyEnv returns the engine's proxy variables from the launcher's environment (ADR 0022): each set variable in both cases,
// since curl reads only the lowercase names and Linux env is case-sensitive; the uppercase name wins, as in Go. Podman hands
// them on to containers it creates and to build RUN steps. nil when no proxy is set (NO_PROXY alone changes nothing).
func proxyEnv(getenv func(string) string) []string {
	get := func(name string) string {
		if v := getenv(name); v != "" {
			return v
		}
		return getenv(strings.ToLower(name))
	}
	var out []string
	set := false
	for _, name := range []string{"HTTP_PROXY", "HTTPS_PROXY", "FTP_PROXY"} {
		if v := get(name); v != "" {
			set = true
			out = append(out, name+"="+v, strings.ToLower(name)+"="+v)
		}
	}
	if !set {
		return nil
	}
	seen := map[string]bool{}
	var list []string
	for _, e := range strings.Split(get("NO_PROXY")+","+engineNoProxy, ",") {
		if e = strings.TrimSpace(e); e != "" && !seen[e] {
			seen[e] = true
			list = append(list, e)
		}
	}
	np := strings.Join(list, ",")
	return append(out, "NO_PROXY="+np, "no_proxy="+np)
}

// redactURL hides the credentials of a proxy URL for printing.
func redactURL(s string) string {
	scheme, rest := "", s
	if i := strings.Index(s, "://"); i >= 0 {
		scheme, rest = s[:i+3], s[i+3:]
	}
	end := strings.IndexAny(rest, "/?#")
	if end < 0 {
		end = len(rest)
	}
	if at := strings.LastIndex(rest[:end], "@"); at >= 0 {
		return scheme + "***@" + rest[at+1:]
	}
	return s
}

// proxyHost is the host name of a proxy variable's value (scheme optional, no credentials, no port).
func proxyHost(s string) string {
	s = redactURL(s)
	if i := strings.Index(s, "://"); i >= 0 {
		s = s[i+3:]
	}
	if i := strings.IndexAny(s, "/?#"); i >= 0 {
		s = s[:i]
	}
	s = s[strings.LastIndex(s, "@")+1:]
	if h, _, err := net.SplitHostPort(s); err == nil {
		s = h
	}
	return strings.Trim(s, "[]")
}

// loopbackProxyWarnings names the proxy variables that point at this computer's loopback: the engine cannot reach it (host
// loopback is off in the NAT), so the proxy must listen on a LAN address and the variable must name that address.
func loopbackProxyWarnings(getenv func(string) string) []string {
	var w []string
	for _, name := range []string{"HTTP_PROXY", "HTTPS_PROXY", "FTP_PROXY"} {
		v := getenv(name)
		if v == "" {
			v = getenv(strings.ToLower(name))
		}
		h := proxyHost(v)
		if v != "" && (strings.EqualFold(h, "localhost") || net.ParseIP(h) != nil && net.ParseIP(h).IsLoopback()) {
			w = append(w, fmt.Sprintf("podman-portable: warning: %s=%s is on this computer's loopback, which the engine cannot reach; let the proxy listen on a LAN address (or 0.0.0.0) and name that address in the variable", name, redactURL(v)))
		}
	}
	return w
}

// engineConfig prepares what the engine start needs from the host (ADR 0022): the proxy environment, the config folder
// <data>/config (created with its empty subfolders so users find it) and the host's trusted roots in <data>/bundle/ca/host.pem.
// A roots failure only warns: the start goes on without them.
func engineConfig(in *instance) (env []string, configDir, hostCADir string, err error) {
	for _, w := range loopbackProxyWarnings(os.Getenv) {
		fmt.Fprintln(os.Stderr, w)
	}
	configDir = in.path("config")
	for _, d := range []string{"containers", "ca"} {
		if err = os.MkdirAll(filepath.Join(configDir, d), 0o755); err != nil {
			return
		}
	}
	hostCADir = filepath.Join(in.path("bundle"), "ca")
	if err = os.MkdirAll(hostCADir, 0o755); err != nil {
		return
	}
	pem, herr := hostRoots()
	if herr != nil {
		fmt.Fprintf(os.Stderr, "podman-portable: warning: the host's trusted CA certificates were not exported (%v); the engine trusts only its own\n", herr)
		pem = nil
	}
	if err = os.WriteFile(filepath.Join(hostCADir, "host.pem"), pem, 0o644); err != nil {
		return
	}
	return proxyEnv(os.Getenv), configDir, hostCADir, nil
}
