package main

import (
	"fmt"
	"path/filepath"
	"strings"
)

// guestPath maps C:\a\b to /mnt/c/a/b, as podman machine and WSL do.
func guestPath(win string) string {
	return "/mnt/" + strings.ToLower(win[:1]) + strings.ReplaceAll(win[2:], `\`, "/")
}

// engineSpec is the OCI bundle config of the engine: Podman's API service on /run/podman/podman.sock only, linked as
// /var/run/docker.sock for containers that mount it; runsc relays the pipe and the host unix socket to it (ADR 0013), root on the engine image, /var/lib/containers on a Windows folder, an optional shared folder.
// root, storage and share are absolute Windows paths; share may be empty. The share is mounted with park-handles=off
// (gvisor-windows ADR 0036) unless shareHandles is "parked" (ADR 0014): no host handle stays open between calls, so
// Windows programs can always replace or exclusively open its files. "" (no record) is short.
// reserve (bytes, 0 = off) is the mount option reserve= of the store and the share (gvisor-windows ADR 0044): the guest
// gets ENOSPC that much before the host folder's volume is full, so the engine can still record exit codes and answer.
// extraDevices are the instance's device nodes after the six standard ones (instanceTable).
// env are extra process variables (proxyEnv); configDir and hostCADir are mounted read-only for engine/engine-config.sh (ADR 0022).
func engineSpec(id, root, storage, share, shareHandles, driver string, reserve int64, env []string, configDir, hostCADir string, extraDevices []m) m {
	reserveOpt := []string{}
	if reserve > 0 {
		reserveOpt = []string{fmt.Sprintf("reserve=%d", reserve)}
	}
	bind := func(dest, src string, extra ...string) m {
		return m{"destination": dest, "type": "bind", "source": src, "options": append([]string{"rbind", "rw", "case-sensitive"}, extra...)}
	}
	tmpfs := func(dest string, opts ...string) m {
		return m{"destination": dest, "type": "tmpfs", "source": "tmpfs", "options": opts}
	}
	mounts := []m{
		{"destination": "/proc", "type": "proc", "source": "proc"},
		tmpfs("/dev", "nosuid", "mode=755", "size=65536k"),
		{"destination": "/dev/pts", "type": "devpts", "source": "devpts", "options": []string{"nosuid", "noexec", "newinstance", "ptmxmode=0666", "mode=0620"}},
		{"destination": "/dev/shm", "type": "tmpfs", "source": "shm", "options": []string{"nosuid", "noexec", "nodev", "mode=1777", "size=65536k"}},
		{"destination": "/sys", "type": "sysfs", "source": "sysfs", "options": []string{"nosuid", "noexec", "nodev", "ro"}},
		{"destination": "/sys/fs/cgroup", "type": "cgroup2", "source": "cgroup2", "options": []string{"nosuid", "noexec", "nodev"}},
		tmpfs("/run", "mode=755"),
		tmpfs("/tmp", "mode=1777"),
		// buildah mounts an overlay with its upperdir in /var/tmp; the Sentry accepts only tmpfs or host-folder uppers for user mounts.
		tmpfs("/var/tmp", "mode=1777"),
		// cache=watched: the store trusts its dentry cache while a watch on the host folder sees changes (a cold pull took 370 s
		// without it, 71 s with it; gvisor-windows docs/results/2t-cold-pull.md). Needs a runsc with that fix; the --share bind keeps the default.
		// host-atime (gvisor-windows ADR 0055): guests cannot set atime in the store, so NTFS keeps its own access time.
		bind("/var/lib/containers", storage, append([]string{"cache=watched", "host-atime"}, reserveOpt...)...),
	}
	if share != "" {
		// Files and folders Windows made (no stored mode) are rwx for everyone, as Docker Desktop shows its Windows binds:
		// a container's non-root user can write the share and run its scripts. Modes the guest sets are kept (ADR 0010).
		opts := []string{"dir-mode=0777", "file-mode=0777"}
		if shareHandles != "parked" {
			opts = append(opts, "park-handles=off")
		}
		mounts = append(mounts, bind(guestPath(share), share, append(opts, reserveOpt...)...))
	}
	// The config folder and the exported host roots, read-only (ADR 0022); case-sensitive as the other binds.
	ro := func(dest, src string) m {
		return m{"destination": dest, "type": "bind", "source": src, "options": []string{"rbind", "ro", "case-sensitive"}}
	}
	mounts = append(mounts, ro(engineConfigDir, configDir), ro(engineHostCADir, hostCADir))
	// The overlay driver falls back to fuse-overlayfs when the image has it; its FUSE daemon cannot run in the sandbox,
	// so it is removed from the engine's writable root (the image keeps it).
	prefix := ""
	if driver == "overlay" {
		prefix = "rm -f /usr/bin/fuse-overlayfs /usr/sbin/fuse-overlayfs; "
	}
	dev := func(path string, minor int) m {
		return m{"path": path, "type": "c", "major": 1, "minor": minor, "fileMode": 438, "uid": 0, "gid": 0}
	}
	major5 := m{"path": "/dev/tty", "type": "c", "major": 5, "minor": 0, "fileMode": 438, "uid": 0, "gid": 0}
	return m{
		"ociVersion": "1.0.2",
		"process": m{
			"terminal": false,
			"user":     m{"uid": 0, "gid": 0},
			"args":     []string{"sh", "-c", prefix + "podman-portable-config; mkdir -p /run/podman /run/containers/storage /var/run; ln -sf /run/podman/podman.sock /var/run/docker.sock; podman-restart-on-start & podman-healthcheck-loop & " + engineServiceExec},
			"env": append([]string{"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/root", "TERM=xterm", "container=podman",
				"CONTAINERS_STORAGE_CONF=/etc/containers/storage.conf",
				// The image bakes storage.conf; the driver comes from here (STORAGE_DRIVER overrides the file).
				"STORAGE_DRIVER=" + driver}, env...),
			"cwd":          "/",
			"capabilities": m{"bounding": caps, "effective": caps, "permitted": caps, "inheritable": caps},
		},
		"root":     m{"path": root, "readonly": false},
		"hostname": id,
		"mounts":   mounts,
		"linux": m{
			"namespaces": []m{{"type": "pid"}, {"type": "network"}, {"type": "ipc"}, {"type": "uts"}, {"type": "mount"}},
			// The /dev tmpfs of the spec hides the Sentry's own; runc would create these nodes.
			"devices": append([]m{dev("/dev/null", 3), dev("/dev/zero", 5), dev("/dev/full", 7), dev("/dev/random", 8), dev("/dev/urandom", 9), major5}, extraDevices...),
		},
		"annotations": m{"dev.gvisor.windows.rootfs-options": "file-mode=0755,dir-mode=0755"},
	}
}

// apiSocket is the engine's API socket inside the sandbox.
const apiSocket = "/run/podman/podman.sock"

// runscArgs are the flags of `runsc run` for the engine; no debug logging. The pipe and the host socket are relayed to the API
// socket in the sandbox, so no TCP port there carries the unauthenticated API (a container reached TCP 8888 at its gateway).
// instFlags are the instance's flags (instanceTable); extra are RUNSC_EXTRA_FLAGS, after them.
func runscArgs(bundle, id, pipe, sock string, instFlags, extra []string) []string {
	a := append([]string{"--network=windows-nat", "--overlay2=root:memory", "--in-sandbox-cgroup=v2"}, linuxParityFlags...)
	a = append(a, fmt.Sprintf("--pipe-forward=%s:%s", apiSocket, pipe), fmt.Sprintf("--unix-forward=%s:%s", apiSocket, sock))
	a = append(a, instFlags...)
	a = append(a, extra...)
	return append(a, "run", "-bundle", filepath.Clean(bundle), id)
}
