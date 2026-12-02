package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestEngineSpec(t *testing.T) {
	raw, err := json.Marshal(engineSpec("podman-x", "/p/rootfs", "/d/storage", "/work", "overlay"))
	if err != nil {
		t.Fatal(err)
	}
	s := string(raw)
	for _, want := range []string{
		`"path":"/p/rootfs"`, `"readonly":false`, `"destination":"/var/lib/containers"`, `"source":"/d/storage"`,
		`"destination":"/work"`, `"source":"/work"`, `"fileMode":438`, `STORAGE_DRIVER=overlay`, `unix:///run/podman/podman.sock`,
		`rm -f /usr/bin/fuse-overlayfs`, `ln -sf /run/podman/podman.sock /var/run/docker.sock`, `podman-healthcheck-loop \u0026 exec podman`,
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
