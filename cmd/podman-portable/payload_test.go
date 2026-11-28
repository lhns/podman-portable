package main

import (
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"testing"
)

func mk(t *testing.T, home string, rel ...string) {
	t.Helper()
	p := filepath.Join(append([]string{home}, rel...)...)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
}

func exists(home, name string) bool {
	_, err := os.Stat(filepath.Join(home, name))
	return err == nil
}

func TestCleanOldVersions(t *testing.T) {
	home := t.TempDir()
	// v2 is current, v1 is old, v0-running is old but an engine uses it, v3.unpack is stale.
	mk(t, home, "v2", "payload.json")
	mk(t, home, "v1", "payload.json")
	mk(t, home, "v1", "gvisor-bin", "runsc")
	mk(t, home, "v0-running", "payload.json")
	mk(t, home, "v3.unpack", "runsc")
	mk(t, home, "instances", "default", "payload.json")
	mk(t, home, "bin", "payload.json")
	mk(t, home, "notes", "readme.txt")
	mk(t, home, "unpack.lock")

	got := cleanOldVersions(home, "v2", "v0-running")
	sort.Strings(got)
	if want := []string{"v1", "v3.unpack"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("removed %v, want %v", got, want)
	}
	for _, n := range []string{"v2", "v0-running", "instances", "bin", "notes", "unpack.lock"} {
		if !exists(home, n) {
			t.Errorf("%s was removed", n)
		}
	}
	for _, n := range []string{"v1", "v3.unpack"} {
		if exists(home, n) {
			t.Errorf("%s was kept", n)
		}
	}
}
