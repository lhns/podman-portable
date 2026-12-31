package main

import (
	"fmt"
	"path/filepath"
)

// engineSpec is the OCI bundle config of the engine: Podman's API service on a unix socket inside the sandbox (the supervisor
// reaches it with runsc exec, so no TCP port of the host carries the API), root on the unpacked engine image, /var/lib/containers on a host folder, an optional shared
// folder mounted at the same path. root, storage and share are absolute paths; share may be empty.
// reserve (bytes, 0 = off) is the mount option reserve= of the store and the share (gvisor-windows ADR 0044): the guest
// gets ENOSPC that much before the host volume is full, so the engine can still record exit codes and answer.
// extraDevices are the instance's device nodes after the six standard ones (instanceTable).
// env are extra process variables (proxyEnv); configDir and hostCADir are mounted read-only for engine/engine-config.sh (ADR 0022).
func engineSpec(id, root, storage, share, driver string, reserve int64, env []string, configDir, hostCADir string, extraDevices []m) m {
	bind := func(dest, src string, extra ...string) m {
		opts := append([]string{"rbind", "rw"}, extra...)
		if reserve > 0 {
			opts = append(opts, fmt.Sprintf("reserve=%d", reserve))
		}
		return m{"destination": dest, "type": "bind", "source": src, "options": opts}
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
		bind("/var/lib/containers", storage),
	}
	if share != "" {
		// park-handles=off: the sandbox keeps no host FD of a share file no guest process has open, so a file deleted on the
		// host frees its space and a full share recovers (gvisor-windows ADR 0045).
		mounts = append(mounts, bind(share, share, "park-handles=off"))
	}
	// The config folder and the exported host roots, read-only (ADR 0022).
	ro := func(dest, src string) m {
		return m{"destination": dest, "type": "bind", "source": src, "options": []string{"rbind", "ro"}}
	}
	mounts = append(mounts, ro(engineConfigDir, configDir), ro(engineHostCADir, hostCADir))
	// The overlay driver falls back to fuse-overlayfs when the image has it; its FUSE daemon cannot run in the sandbox.
	prefix := ""
	if driver == "overlay" {
		prefix = "rm -f /usr/bin/fuse-overlayfs /usr/sbin/fuse-overlayfs; "
	}
	dev := func(path string, major, minor int) m {
		return m{"path": path, "type": "c", "major": major, "minor": minor, "fileMode": 438, "uid": 0, "gid": 0}
	}
	return m{
		"ociVersion": "1.0.2",
		"process": m{
			"terminal": false,
			"user":     m{"uid": 0, "gid": 0},
			"args":     []string{"sh", "-c", prefix + "podman-portable-config; mkdir -p /run/podman /run/containers/storage /var/run; ln -sf /run/podman/podman.sock /var/run/docker.sock; podman-restart-on-start & podman-healthcheck-loop & " + engineServiceExec},
			"env": append([]string{"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/root", "TERM=xterm", "container=podman",
				"CONTAINERS_STORAGE_CONF=/etc/containers/storage.conf", "STORAGE_DRIVER=" + driver}, env...),
			"cwd":          "/",
			"capabilities": m{"bounding": caps, "effective": caps, "permitted": caps, "inheritable": caps},
		},
		"root":     m{"path": root, "readonly": false},
		"hostname": id,
		"mounts":   mounts,
		// No network namespace: with the user-space NAT the sandbox stays in the host's, as the spike proved.
		"linux": m{
			"namespaces": []m{{"type": "pid"}, {"type": "ipc"}, {"type": "uts"}, {"type": "mount"}},
			"devices":    append([]m{dev("/dev/null", 1, 3), dev("/dev/zero", 1, 5), dev("/dev/full", 1, 7), dev("/dev/random", 1, 8), dev("/dev/urandom", 1, 9), dev("/dev/tty", 5, 0)}, extraDevices...),
		},
	}
}

// runscFlags are runsc's global flags for the engine on Linux (also for kill and delete): rootless, no cgroup setup, the
// user-space NAT, the root overlay in memory. natDNS may be empty. extra are the instance's flags (instanceTable), last.
func runscFlags(state string, natDNS string, extra []string) []string {
	f := []string{"--rootless", "--ignore-cgroups", "--platform=systrap", "--root", filepath.Clean(state),
		"--network=windows-nat", "--overlay2=root:memory", "--in-sandbox-cgroup=v2"}
	f = append(f, linuxParityFlags...)
	if natDNS != "" {
		f = append(f, "--nat-dns="+natDNS)
	}
	return append(f, extra...)
}
