package main

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
)

func TestEngineSpec(t *testing.T) {
	raw, err := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "/work", "overlay", 256<<20, nil, "/d/config", "/d/bundle/ca", nil))
	if err != nil {
		t.Fatal(err)
	}
	s := string(raw)
	for _, want := range []string{
		`"path":"/p/rootfs"`, `"readonly":false`, `"destination":"/var/lib/containers"`, `"source":"/d/storage"`,
		`"destination":"/work"`, `"source":"/work"`, `"fileMode":438`, `STORAGE_DRIVER=overlay`, `unix:///run/podman/podman.sock`,
		`rm -f /usr/bin/fuse-overlayfs`, `ln -sf /run/podman/podman.sock /var/run/docker.sock`, `podman-restart-on-start \u0026 podman-healthcheck-loop \u0026 c=$(command -v catatonit) || c=/usr/libexec/podman/catatonit; exec \"$c\" -- podman --log-level=info system service`,
	} {
		if !strings.Contains(s, want) {
			t.Errorf("spec lacks %s", want)
		}
	}
	for _, bad := range []string{`"type":"network"`, `case-sensitive`, `windows`} {
		if strings.Contains(s, bad) {
			t.Errorf("spec has %s", bad)
		}
	}
	if len(caps) != 41 {
		t.Errorf("%d capabilities, want 41", len(caps))
	}
}

// --disk-reserve: reserve=<bytes> on the store and the share binds, absent with 0; the share (only) keeps no parked handles.
func TestEngineSpecReserve(t *testing.T) {
	on, _ := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "/work", "overlay", 256<<20, nil, "/d/config", "/d/bundle/ca", nil))
	s := string(on)
	if !strings.Contains(s, `"options":["rbind","rw","reserve=268435456"],"source":"/d/storage"`) ||
		!strings.Contains(s, `"options":["rbind","rw","park-handles=off","reserve=268435456"],"source":"/work"`) {
		t.Errorf("reserve or park-handles missing on the binds: %s", s)
	}
	off, _ := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "/work", "overlay", 0, nil, "/d/config", "/d/bundle/ca", nil))
	s = string(off)
	if strings.Contains(s, "reserve") || strings.Count(s, "park-handles=off") != 1 {
		t.Errorf("reserve 0: %s", s)
	}
}

func TestNameserver(t *testing.T) {
	got := pickNameserver([]string{"127.0.0.53"}, []string{"fe80::1", "168.63.129.16"})
	if got != "168.63.129.16:53" {
		t.Error(got)
	}
	if got := pickNameserver([]string{"127.0.0.53"}, nil); got != "127.0.0.53:53" {
		t.Error(got)
	}
	if got := pickNameserver([]string{"2001:db8::1", "192.168.1.1"}, nil); got != "192.168.1.1:53" {
		t.Error(got)
	}
	if got := pickNameserver(nil, nil); got != "" {
		t.Error(got)
	}
}

// The proxy variables reach the engine's process, the config folder and the host roots are read-only mounts, and the
// config script runs before the service starts (ADR 0022).
func TestEngineSpecConfigAndProxy(t *testing.T) {
	env := proxyEnv(func(k string) string { return map[string]string{"HTTPS_PROXY": "http://p:3128"}[k] })
	raw, _ := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "", "overlay", 256<<20, env, "/d/config", "/d/bundle/ca", nil))
	s := string(raw)
	for _, want := range []string{
		`"HTTPS_PROXY=http://p:3128"`, `"https_proxy=http://p:3128"`,
		`"destination":"/run/podman-portable/config","options":["rbind","ro"],"source":"/d/config"`,
		`"destination":"/run/podman-portable/host-ca","options":["rbind","ro"],"source":"/d/bundle/ca"`,
	} {
		if !strings.Contains(s, want) {
			t.Errorf("spec lacks %s: %s", want, s)
		}
	}
	if i, j := strings.Index(s, "podman-portable-config;"), strings.Index(s, "system service"); i < 0 || j < i {
		t.Errorf("podman-portable-config must run before the service: %s", s)
	}
}

// The default engine keeps the six standard devices; android adds mapper/control and loop0..63 after them.
func TestEngineSpecDevices(t *testing.T) {
	home := t.TempDir()
	def := devicesOf(engineSpec("podman-x", "/p/rootfs", "/d/storage", "", "overlay", 0, nil, "/d/config", "/d/bundle/ca", newInstance(home, instDefault).extraDevices))
	if len(def) != 6 || def[5]["path"] != "/dev/tty" {
		t.Errorf("default devices: %v", def)
	}
	and := devicesOf(engineSpec("podman-x", "/p/rootfs", "/d/storage", "", "overlay", 0, nil, "/d/config", "/d/bundle/ca", newInstance(home, instAndroid).extraDevices))
	if len(and) != 6+65 || and[5]["path"] != "/dev/tty" || and[6]["path"] != "/dev/mapper/control" || and[7]["path"] != "/dev/loop0" || and[70]["path"] != "/dev/loop63" {
		t.Errorf("android devices: %d, %v ... %v", len(and), and[6], and[len(and)-1])
	}
}

// The default instance's runsc flags are unchanged; android's are those plus its three.
func TestRunscFlagsPerInstance(t *testing.T) {
	home := t.TempDir()
	base := runscFlags("/s", "1.1.1.1:53", nil)
	def := runscFlags("/s", "1.1.1.1:53", newInstance(home, instDefault).extraFlags)
	if strings.Join(def, " ") != strings.Join(base, " ") || strings.Contains(strings.Join(def, " "), "--binder") {
		t.Errorf("default flags changed: %v", def)
	}
	and := runscFlags("/s", "1.1.1.1:53", newInstance(home, instAndroid).extraFlags)
	if strings.Join(and, " ") != strings.Join(base, " ")+" --binder --ebpf --kernel-release=6.6.0" {
		t.Errorf("android flags: %v", and)
	}
}

// The socket folder is per instance under XDG_RUNTIME_DIR, and falls back to the instance's data folder.
func TestSocketPathPerInstance(t *testing.T) {
	home, run := t.TempDir(), t.TempDir()
	t.Setenv("XDG_RUNTIME_DIR", run)
	// The default engine keeps the path of releases before the android instance: users' DOCKER_HOST and connections name it.
	if got := socketPath(newInstance(home, instDefault)); got != filepath.Join(run, "podman-portable", "podman.sock") {
		t.Errorf("default: %s", got)
	}
	if got := socketPath(newInstance(home, instAndroid)); got != filepath.Join(run, "podman-portable", "android", "podman.sock") {
		t.Errorf("android: %s", got)
	}
	t.Setenv("XDG_RUNTIME_DIR", "")
	if got := socketPath(newInstance(home, instAndroid)); got != filepath.Join(home, "instances", "android", "sock", "podman.sock") {
		t.Errorf("fallback: %s", got)
	}
}
