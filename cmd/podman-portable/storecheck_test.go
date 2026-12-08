package main

import (
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"testing"
	"time"
)

func TestStoreCheckLines(t *testing.T) {
	for _, c := range []struct {
		name, body string
		want       []string
	}{
		{"clean", `{"Errors":false,"Layers":null,"RemovedLayers":null}`, nil},
		{"images", `{"Errors":true,"RemovedLayers":["l1"],"RemovedImages":{"abcdef0123456789":["docker.io/library/alpine:3.20"],"fedcba9876543210":[]}}`, []string{
			"podman-portable: removed damaged image docker.io/library/alpine:3.20 (files of it were missing; pull it again)",
			"podman-portable: removed damaged image fedcba987654 (files of it were missing; pull it again)"}},
		{"layers only", `{"Errors":true,"RemovedLayers":["l1","l2"]}`, []string{"podman-portable: removed 2 damaged layers (files of them were missing; pull the images again)"}},
	} {
		got, err := storeCheckLines([]byte(c.body))
		if err != nil || !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %q, %v; want %q", c.name, got, err, c.want)
		}
	}
	if _, err := storeCheckLines([]byte("nope")); err == nil {
		t.Error("garbage parsed")
	}
}

func TestInTempDir(t *testing.T) {
	tmp := filepath.Join(t.TempDir(), "Temp")
	for _, c := range []struct {
		dir  string
		want bool
	}{
		{tmp, true},
		{filepath.Join(tmp, "pp", "instances"), true},
		{filepath.Join(tmp, "pp") + string(filepath.Separator), true},
		{tmp + "-other", false},
		{tmp + "2", false},
		{filepath.Dir(tmp), false},
		{"relative", false},
	} {
		if got := inTempDir(c.dir, tmp); got != c.want {
			t.Errorf("inTempDir(%q, %q) = %v", c.dir, tmp, got)
		}
	}
	if runtime.GOOS == "windows" && !inTempDir(`C:\USERS\x\appdata\local\TEMP\a`, `c:\users\X\AppData\Local\Temp`) {
		t.Error("case-insensitive match failed")
	}
}

// A store with image layers a and b and a container layer c, each with a dir tree; times are set explicitly.
func storeFixture(t *testing.T, base time.Time) string {
	t.Helper()
	store := t.TempDir()
	must := func(err error) {
		if err != nil {
			t.Fatal(err)
		}
	}
	for _, id := range []string{"a", "b", "c"} {
		must(os.MkdirAll(filepath.Join(store, "overlay", id, "diff", "etc"), 0o755))
		must(os.WriteFile(filepath.Join(store, "overlay", id, "diff", "etc", "f"), []byte("x"), 0o644))
		must(os.WriteFile(filepath.Join(store, "overlay", id, "link"), []byte("L"), 0o644))
		for _, p := range []string{filepath.Join(store, "overlay", id, "link"), filepath.Join(store, "overlay", id, "diff", "etc"), filepath.Join(store, "overlay", id, "diff")} {
			must(os.Chtimes(p, base, base))
		}
	}
	must(os.MkdirAll(filepath.Join(store, "overlay-layers"), 0o755))
	must(os.MkdirAll(filepath.Join(store, "overlay-containers"), 0o755))
	must(os.WriteFile(filepath.Join(store, "overlay-layers", "layers.json"), []byte(`[{"id":"a"},{"id":"b"},{"id":"c"}]`), 0o644))
	must(os.WriteFile(filepath.Join(store, "overlay-containers", "containers.json"), []byte(`[{"id":"x","layer":"c"}]`), 0o644))
	return store
}

func TestImageLayersChangedSince(t *testing.T) {
	base := time.Now().Add(-time.Hour).Truncate(time.Second)
	later := base.Add(10 * time.Minute)
	store := storeFixture(t, base)
	if imageLayersChangedSince(store, base.Add(time.Minute)) {
		t.Error("fresh layers flagged")
	}
	if imageLayersChangedSince(filepath.Join(store, "none"), base) {
		t.Error("a missing store flagged")
	}
	// a file deleted from a layer bumps its directory
	if err := os.Chtimes(filepath.Join(store, "overlay", "b", "diff", "etc"), later, later); err != nil {
		t.Fatal(err)
	}
	if !imageLayersChangedSince(store, base.Add(time.Minute)) {
		t.Error("changed directory of an image layer not flagged")
	}
	if imageLayersChangedSince(store, later.Add(time.Minute)) {
		t.Error("marker newer than the change still flagged")
	}
	// the diff root counts too
	if err := os.Chtimes(filepath.Join(store, "overlay", "b", "diff", "etc"), base, base); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(filepath.Join(store, "overlay", "a", "diff"), later, later); err != nil {
		t.Fatal(err)
	}
	if !imageLayersChangedSince(store, base.Add(time.Minute)) {
		t.Error("changed diff root not flagged")
	}
	// a layer created after the change (link newer) is not flagged
	if err := os.Chtimes(filepath.Join(store, "overlay", "a", "link"), later, later); err != nil {
		t.Fatal(err)
	}
	if imageLayersChangedSince(store, base.Add(time.Minute)) {
		t.Error("layer whose link is as new as its dirs flagged")
	}
}

func TestImageLayersChangedSinceIgnoresContainerLayers(t *testing.T) {
	base := time.Now().Add(-time.Hour).Truncate(time.Second)
	store := storeFixture(t, base)
	later := base.Add(10 * time.Minute)
	if err := os.Chtimes(filepath.Join(store, "overlay", "c", "diff", "etc"), later, later); err != nil {
		t.Fatal(err)
	}
	if imageLayersChangedSince(store, base.Add(time.Minute)) {
		t.Error("container layer flagged")
	}
	os.WriteFile(filepath.Join(store, "overlay-layers", "volatile-layers.json"), []byte(`[{"id":"a"}]`), 0o644)
	os.Chtimes(filepath.Join(store, "overlay", "a", "diff"), later, later)
	if imageLayersChangedSince(store, base.Add(time.Minute)) {
		t.Error("volatile layer flagged")
	}
}
