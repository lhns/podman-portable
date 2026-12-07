package main

import (
	"archive/tar"
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

type tarEntry struct {
	name, link string
	typ        byte
	body       string
}

func writeTar(t *testing.T, path string, es []tarEntry) {
	t.Helper()
	var b bytes.Buffer
	tw := tar.NewWriter(&b)
	for _, e := range es {
		h := &tar.Header{Name: e.name, Typeflag: e.typ, Linkname: e.link, Mode: 0o755, Size: int64(len(e.body))}
		if err := tw.WriteHeader(h); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(e.body)); err != nil {
			t.Fatal(err)
		}
	}
	tw.Close()
	if err := os.WriteFile(path, b.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

func needSymlink(t *testing.T, dir string) {
	t.Helper()
	l := filepath.Join(dir, "probe-link")
	if err := os.Symlink(dir, l); err != nil {
		t.Skipf("no symlinks here: %v", err)
	}
	os.Remove(l)
}

// A later entry must not be written through a symlink an earlier entry created.
func TestExtractTarRefusesWriteThroughLink(t *testing.T) {
	tmp := t.TempDir()
	needSymlink(t, tmp)
	outside := filepath.Join(tmp, "outside")
	os.Mkdir(outside, 0o755)
	for name, es := range map[string][]tarEntry{
		"file": {{name: "a", typ: tar.TypeSymlink, link: outside}, {name: "a/evil", typ: tar.TypeReg, body: "x"}},
		"dir":  {{name: "a", typ: tar.TypeSymlink, link: outside}, {name: "a/", typ: tar.TypeDir}},
		"hard": {{name: "a", typ: tar.TypeSymlink, link: outside}, {name: "a/f", typ: tar.TypeLink, link: "a/f"}},
	} {
		src := filepath.Join(tmp, name+".tar")
		writeTar(t, src, es)
		if err := extractTar(src, filepath.Join(tmp, "dst-"+name)); err == nil {
			t.Errorf("%s: extraction through a link succeeded", name)
		}
	}
	if m, _ := filepath.Glob(filepath.Join(outside, "*")); len(m) != 0 {
		t.Fatalf("wrote outside the target: %v", m)
	}
}

// Links, also absolute ones, are extracted as they are; only writing through one is refused.
func TestExtractTarKeepsAbsoluteLinks(t *testing.T) {
	tmp := t.TempDir()
	needSymlink(t, tmp)
	src := filepath.Join(tmp, "ok.tar")
	writeTar(t, src, []tarEntry{
		{name: "usr/bin/", typ: tar.TypeDir},
		{name: "usr/bin/sh", typ: tar.TypeReg, body: "sh"},
		{name: "bin", typ: tar.TypeSymlink, link: "/usr/bin"},
		{name: "usr/bin/sh2", typ: tar.TypeLink, link: "usr/bin/sh"},
	})
	dst := filepath.Join(tmp, "dst")
	if err := extractTar(src, dst); err != nil {
		t.Fatal(err)
	}
	if got, err := os.Readlink(filepath.Join(dst, "bin")); err != nil || filepath.ToSlash(got) != "/usr/bin" {
		t.Fatalf("bin link = %q, %v", got, err)
	}
	if b, err := os.ReadFile(filepath.Join(dst, "usr/bin/sh2")); err != nil || string(b) != "sh" {
		t.Fatalf("hard link: %q, %v", b, err)
	}
}
