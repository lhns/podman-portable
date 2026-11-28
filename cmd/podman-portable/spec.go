package main

import (
	"fmt"
	"path/filepath"
	"strings"
)

type m = map[string]any

var caps = []string{
	"CAP_CHOWN", "CAP_DAC_OVERRIDE", "CAP_DAC_READ_SEARCH", "CAP_FOWNER", "CAP_FSETID", "CAP_KILL", "CAP_SETGID", "CAP_SETUID", "CAP_SETPCAP",
	"CAP_LINUX_IMMUTABLE", "CAP_NET_BIND_SERVICE", "CAP_NET_BROADCAST", "CAP_NET_ADMIN", "CAP_NET_RAW", "CAP_IPC_LOCK", "CAP_IPC_OWNER",
	"CAP_SYS_MODULE", "CAP_SYS_RAWIO", "CAP_SYS_CHROOT", "CAP_SYS_PTRACE", "CAP_SYS_PACCT", "CAP_SYS_ADMIN", "CAP_SYS_BOOT", "CAP_SYS_NICE",
	"CAP_SYS_RESOURCE", "CAP_SYS_TIME", "CAP_SYS_TTY_CONFIG", "CAP_MKNOD", "CAP_LEASE", "CAP_AUDIT_WRITE", "CAP_AUDIT_CONTROL", "CAP_SETFCAP",
	"CAP_MAC_OVERRIDE", "CAP_MAC_ADMIN", "CAP_SYSLOG", "CAP_WAKE_ALARM", "CAP_BLOCK_SUSPEND", "CAP_AUDIT_READ",
	"CAP_PERFMON", "CAP_BPF", "CAP_CHECKPOINT_RESTORE",
}

// guestPath maps C:\a\b to /mnt/c/a/b, as podman machine and WSL do.
func guestPath(win string) string {
	return "/mnt/" + strings.ToLower(win[:1]) + strings.ReplaceAll(win[2:], `\`, "/")
}

// engineSpec is the OCI bundle config of the engine: Podman's API service on guest TCP port 8888 (runsc relays it to the pipe
// and the unix socket), root on the engine image, /var/lib/containers on a Windows folder, an optional shared folder.
// root, storage and share are absolute Windows paths; share may be empty.
func engineSpec(id, root, storage, share, driver string) m {
	bind := func(dest, src string) m {
		return m{"destination": dest, "type": "bind", "source": src, "options": []string{"rbind", "rw", "case-sensitive"}}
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
		mounts = append(mounts, bind(guestPath(share), share))
	}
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
			"args":     []string{"sh", "-c", prefix + "mkdir -p /run/podman /run/containers/storage; exec podman --log-level=info system service --time=0 tcp://0.0.0.0:8888"},
			"env": []string{"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/root", "TERM=xterm", "container=podman",
				"CONTAINERS_STORAGE_CONF=/etc/containers/storage.conf",
				// The image bakes storage.conf; the driver comes from here (STORAGE_DRIVER overrides the file).
				"STORAGE_DRIVER=" + driver},
			"cwd":          "/",
			"capabilities": m{"bounding": caps, "effective": caps, "permitted": caps, "inheritable": caps},
		},
		"root":     m{"path": root, "readonly": false},
		"hostname": id,
		"mounts":   mounts,
		"linux": m{
			"namespaces": []m{{"type": "pid"}, {"type": "network"}, {"type": "ipc"}, {"type": "uts"}, {"type": "mount"}},
			// The /dev tmpfs of the spec hides the Sentry's own; runc would create these nodes.
			"devices": []m{dev("/dev/null", 3), dev("/dev/zero", 5), dev("/dev/full", 7), dev("/dev/random", 8), dev("/dev/urandom", 9), major5},
		},
		"annotations": m{"dev.gvisor.windows.rootfs-options": "file-mode=0755,dir-mode=0755"},
	}
}

// runscArgs are the flags of `runsc run` for the engine; no debug logging.
func runscArgs(bundle, id, pipe, sock string, extra []string) []string {
	a := []string{"--network=windows-nat", "--overlay2=root:memory", "--in-sandbox-cgroup=v2",
		fmt.Sprintf("--pipe-forward=8888:%s", pipe), fmt.Sprintf("--unix-forward=8888:%s", sock)}
	a = append(a, extra...)
	return append(a, "run", "-bundle", filepath.Clean(bundle), id)
}
