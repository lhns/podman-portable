package main

import (
	"encoding/json"
	"strings"
	"testing"
)

// The spec must match what podman-engine.ps1 of gvisor-windows produced: these are the properties the engine depends on.
func TestEngineSpec(t *testing.T) {
	spec := engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, `D:\work`, "overlay")
	raw, err := json.Marshal(spec)
	if err != nil {
		t.Fatal(err)
	}
	s := string(raw)
	for _, want := range []string{
		`"ociVersion":"1.0.2"`, `"path":"C:\\p\\podman.erofs"`, `"readonly":false`,
		`"destination":"/var/lib/containers"`, `"source":"C:\\d\\storage"`, `"case-sensitive"`,
		`"destination":"/mnt/d/work"`, `"source":"D:\\work"`,
		`"fileMode":438`, `"dev.gvisor.windows.rootfs-options":"file-mode=0755,dir-mode=0755"`,
		`rm -f /usr/bin/fuse-overlayfs /usr/sbin/fuse-overlayfs; mkdir -p /run/podman`, `tcp://0.0.0.0:8888`, `ln -sf /run/podman/podman.sock /var/run/docker.sock`, `system service --time=0 unix:///run/podman/podman.sock & podman-healthcheck-loop`, `podman-healthcheck-loop \u0026 exec podman`,
		`STORAGE_DRIVER=overlay`, `CONTAINERS_STORAGE_CONF=/etc/containers/storage.conf`, `CAP_CHECKPOINT_RESTORE`,
		`"hostname":"podman-x"`,
	} {
		if !strings.Contains(s, want) {
			t.Errorf("spec lacks %s", want)
		}
	}
	// cache=watched is on the store bind only, not on the shared folder; the share's default modes are rwx for all.
	store := `"options":["rbind","rw","case-sensitive","cache=watched"],"source":"C:\\d\\storage"`
	share := `"options":["rbind","rw","case-sensitive","dir-mode=0777","file-mode=0777"],"source":"D:\\work"`
	if !strings.Contains(s, store) || !strings.Contains(s, share) || strings.Count(s, "cache=watched") != 1 {
		t.Errorf("cache=watched must be on the store bind only: %s", s)
	}
	if n := len(caps); n != 41 {
		t.Errorf("%d capabilities, want 41", n)
	}
	vfs, _ := json.Marshal(engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, "", "vfs"))
	if strings.Contains(string(vfs), "fuse-overlayfs") || strings.Contains(string(vfs), "/mnt/") {
		t.Error("vfs without share must not remove fuse-overlayfs or mount a share")
	}
}

func TestGuestPath(t *testing.T) {
	if g := guestPath(`C:\a\b`); g != "/mnt/c/a/b" {
		t.Error(g)
	}
}
