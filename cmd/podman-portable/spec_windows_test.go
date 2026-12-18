package main

import (
	"encoding/json"
	"strings"
	"testing"
)

// The spec must match what podman-engine.ps1 of gvisor-windows produced: these are the properties the engine depends on.
func TestEngineSpec(t *testing.T) {
	spec := engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, `D:\work`, "", "overlay", 0, nil, `C:\c`, `C:\h`)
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
		`rm -f /usr/bin/fuse-overlayfs /usr/sbin/fuse-overlayfs; podman-portable-config; mkdir -p /run/podman`, `ln -sf /run/podman/podman.sock /var/run/docker.sock`, `podman-restart-on-start \u0026 podman-healthcheck-loop \u0026 c=$(command -v catatonit) || c=/usr/libexec/podman/catatonit; exec \"$c\" -- podman --log-level=info system service --time=0 unix:///run/podman/podman.sock"`,
		`STORAGE_DRIVER=overlay`, `CONTAINERS_STORAGE_CONF=/etc/containers/storage.conf`, `CAP_CHECKPOINT_RESTORE`,
		`"hostname":"podman-x"`,
	} {
		if !strings.Contains(s, want) {
			t.Errorf("spec lacks %s", want)
		}
	}
	// cache=watched is on the store bind only, not on the shared folder; the share's default modes are rwx for all.
	store := `"options":["rbind","rw","case-sensitive","cache=watched","host-atime"],"source":"C:\\d\\storage"`
	share := `"options":["rbind","rw","case-sensitive","dir-mode=0777","file-mode=0777","park-handles=off"],"source":"D:\\work"`
	if !strings.Contains(s, store) || !strings.Contains(s, share) || strings.Count(s, "cache=watched") != 1 {
		t.Errorf("cache=watched must be on the store bind only: %s", s)
	}
	if n := len(caps); n != 41 {
		t.Errorf("%d capabilities, want 41", n)
	}
	vfs, _ := json.Marshal(engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, "", "", "vfs", 256<<20, nil, `C:\c`, `C:\h`))
	if strings.Contains(string(vfs), "fuse-overlayfs") || strings.Contains(string(vfs), "/mnt/") {
		t.Error("vfs without share must not remove fuse-overlayfs or mount a share")
	}
}

// The share bind gets park-handles=off unless --share-handles is parked; "" (no record, an engine.json of an older build)
// is short. The store bind never gets it.
func TestEngineSpecShareHandles(t *testing.T) {
	for _, c := range []struct {
		handles string
		want    bool
	}{{"", true}, {"parked", false}, {"short", true}} {
		raw, _ := json.Marshal(engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, `D:\work`, c.handles, "overlay", 0, nil, `C:\c`, `C:\h`))
		share := `"options":["rbind","rw","case-sensitive","dir-mode=0777","file-mode=0777","park-handles=off"],"source":"D:\\work"`
		if got := strings.Contains(string(raw), share); got != c.want || strings.Count(string(raw), "park-handles") > 1 {
			t.Errorf("--share-handles %q: park-handles=off on the share %v, want %v: %s", c.handles, got, c.want, raw)
		}
	}
}

// --disk-reserve: reserve=<bytes> on the store and the share binds, absent with 0.
func TestEngineSpecReserve(t *testing.T) {
	on, _ := json.Marshal(engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, `D:\work`, "", "overlay", 256<<20, nil, `C:\c`, `C:\h`))
	if n := strings.Count(string(on), `"reserve=268435456"`); n != 2 {
		t.Errorf("reserve on %d binds, want 2: %s", n, on)
	}
	off, _ := json.Marshal(engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, `D:\work`, "", "overlay", 0, nil, `C:\c`, `C:\h`))
	if strings.Contains(string(off), "reserve") {
		t.Errorf("reserve 0 left the option in: %s", off)
	}
}

// host-atime (gvisor-windows ADR 0055) is on the store bind only, not on the share.
func TestEngineSpecHostAtimeOnStoreOnly(t *testing.T) {
	spec := engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, `D:\work`, "", "overlay", 0, nil, `C:\c`, `C:\h`)
	raw, _ := json.Marshal(spec)
	var back struct {
		Mounts []struct {
			Destination string
			Options     []string
		}
	}
	if err := json.Unmarshal([]byte(`{"mounts":`+mountsJSON(t, raw)+`}`), &back); err != nil {
		t.Fatal(err)
	}
	for _, mt := range back.Mounts {
		has := strings.Contains(strings.Join(mt.Options, ","), "host-atime")
		if want := mt.Destination == "/var/lib/containers"; has != want {
			t.Errorf("%s: host-atime %v, want %v", mt.Destination, has, want)
		}
	}
}

func mountsJSON(t *testing.T, raw []byte) string {
	t.Helper()
	var top map[string]json.RawMessage
	if err := json.Unmarshal(raw, &top); err != nil {
		t.Fatal(err)
	}
	return string(top["mounts"])
}

// An engine.json of a build before --share-handles has no shareHandles: an upgrade starts the new engine with short handles.
func TestOldEngineStateMeansShortHandles(t *testing.T) {
	var st engineState
	if err := json.Unmarshal([]byte(`{"pid":1,"id":"podman-x","sock":"s","driver":"overlay","share":"D:\\work","runsc":"r","version":"v0.4.0"}`), &st); err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, st.Share, st.ShareHandles, st.Driver, 0, nil, `C:\c`, `C:\h`))
	if !strings.Contains(string(raw), `"park-handles=off"],"source":"D:\\work"`) {
		t.Errorf("old state %+v: the share is not mounted with short handles: %s", st, raw)
	}
}

func TestGuestPath(t *testing.T) {
	if g := guestPath(`C:\a\b`); g != "/mnt/c/a/b" {
		t.Error(g)
	}
}

// The proxy variables reach the engine's process, the config folder and the host roots are read-only mounts, and the
// config script runs before the service starts (ADR 0022).
func TestEngineSpecConfigAndProxy(t *testing.T) {
	env := proxyEnv(func(k string) string { return map[string]string{"HTTPS_PROXY": "http://p:3128"}[k] })
	raw, _ := json.Marshal(engineSpec("podman-x", `C:\p\podman.erofs`, `C:\d\storage`, "", "", "overlay", 256<<20, env, `C:\d\config`, `C:\d\bundle\ca`))
	s := string(raw)
	for _, want := range []string{
		`"HTTPS_PROXY=http://p:3128"`, `"https_proxy=http://p:3128"`,
		`"destination":"/run/podman-portable/config","options":["rbind","ro","case-sensitive"],"source":"C:\\d\\config"`,
		`"destination":"/run/podman-portable/host-ca","options":["rbind","ro","case-sensitive"],"source":"C:\\d\\bundle\\ca"`,
	} {
		if !strings.Contains(s, want) {
			t.Errorf("spec lacks %s: %s", want, s)
		}
	}
	if i, j := strings.Index(s, "podman-portable-config;"), strings.Index(s, "system service"); i < 0 || j < i {
		t.Errorf("podman-portable-config must run before the service: %s", s)
	}
	// The store (no share here) is the only bind with reserve=.
	if strings.Count(s, "reserve=") != 1 {
		t.Errorf("the ro mounts must not carry reserve: %s", s)
	}
}

// --text-cache-mb sets WINSTUB_TEXTCACHE_MB for runsc, replacing the user's own; empty leaves it alone. The cache on disk
// is on by default, in the given folder, unless the user set WINSTUB_TEXTCACHE_DIR (an empty value turns it off).
func TestRunscEnvTextCache(t *testing.T) {
	base := []string{"A=1", "winstub_textcache_mb=999"}
	if got := runscEnv(base, "", `C:\h\patchcache`); strings.Join(got, ";") != `A=1;winstub_textcache_mb=999;WINSTUB_TEXTCACHE_DIR=C:\h\patchcache` {
		t.Errorf("no option: %v", got)
	}
	if got := runscEnv(base, "512", `C:\h\patchcache`); strings.Join(got, ";") != `A=1;WINSTUB_TEXTCACHE_MB=512;WINSTUB_TEXTCACHE_DIR=C:\h\patchcache` {
		t.Errorf("--text-cache-mb 512: %v", got)
	}
	if got := runscEnv([]string{"A=1", "winstub_textcache_dir="}, "", `C:\h\patchcache`); strings.Join(got, ";") != "A=1;winstub_textcache_dir=" {
		t.Errorf("user's own WINSTUB_TEXTCACHE_DIR: %v", got)
	}
}
