package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestEngineSpec(t *testing.T) {
	raw, err := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "/work", "overlay", 256<<20, nil, "/d/config", "/d/bundle/ca"))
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
	on, _ := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "/work", "overlay", 256<<20, nil, "/d/config", "/d/bundle/ca"))
	s := string(on)
	if !strings.Contains(s, `"options":["rbind","rw","reserve=268435456"],"source":"/d/storage"`) ||
		!strings.Contains(s, `"options":["rbind","rw","park-handles=off","reserve=268435456"],"source":"/work"`) {
		t.Errorf("reserve or park-handles missing on the binds: %s", s)
	}
	off, _ := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "/work", "overlay", 0, nil, "/d/config", "/d/bundle/ca"))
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
	raw, _ := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "", "overlay", 256<<20, env, "/d/config", "/d/bundle/ca"))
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
