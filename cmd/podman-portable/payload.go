package main

import (
	"bytes"
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/klauspost/compress/zstd"
)

// The payload (runsc.exe and the engine image, zstd-compressed, with their hashes in payload.json) is put into assets/ by
// CI before the build (ci/pack.sh). A build without it still compiles (go vet) but cannot start an engine.
//
//go:embed assets
var assets embed.FS

// version is set by the release build (-ldflags "-X main.version=...").
var version = "dev"

// payloadFile is one unpacked file: Name is its path below the payload folder ("gvisor-bin/x" for a subfolder; its zstd asset
// is assets/<Name with / as __>.zst). A file with Extract is a tar that is unpacked into that folder and then deleted.
type payloadFile struct {
	Name    string `json:"name"`
	Size    int64  `json:"size"`
	SHA256  string `json:"sha256"`
	Extract string `json:"extract,omitempty"`
}

func (f payloadFile) asset() string {
	return "assets/" + strings.ReplaceAll(f.Name, "/", "__") + ".zst"
}

type payloadInfo struct {
	Files            []payloadFile `json:"files"`
	Image            string        `json:"image"`
	PodmanVersion    string        `json:"podmanVersion"`
	GvisorWindowsRef string        `json:"gvisorWindowsRef"`
}

var unsafeName = regexp.MustCompile(`[^A-Za-z0-9._-]`)

// versionDir is the folder name of this build's unpacked payload.
func versionDir() string { return unsafeName.ReplaceAllString(version, "_") }

func embeddedInfo() ([]byte, *payloadInfo, error) {
	raw, err := assets.ReadFile("assets/payload.json")
	if err != nil {
		return nil, nil, fmt.Errorf("this build carries no payload (built without ci/pack.sh output)")
	}
	var info payloadInfo
	if err := json.Unmarshal(raw, &info); err != nil {
		return nil, nil, err
	}
	return raw, &info, nil
}

// ensurePayload returns the folder holding runsc, the engine image and payload.json. A launcher that carries the payload
// unpacks it into <home>\<version> unless it is there already from this very payload; a launcher without one (the zip)
// uses the files beside the exe.
func ensurePayload(home string) (string, error) {
	raw, info, err := embeddedInfo()
	if err != nil {
		return besidePayload()
	}
	if err := os.MkdirAll(home, 0o755); err != nil {
		return "", err
	}
	release, err := lockFile(filepath.Join(home, "unpack.lock"), 15*time.Minute)
	if err != nil {
		return "", err
	}
	defer release()
	dir := filepath.Join(home, versionDir())
	if payloadPresent(dir, raw, info) {
		return dir, nil
	}
	tmp := dir + ".unpack"
	began := time.Now()
	fmt.Fprintf(os.Stderr, "podman-portable: unpacking the engine to %s (about 400 MB; this happens once per version)\n", dir)
	if err := os.RemoveAll(tmp); err != nil {
		return "", err
	}
	if err := os.MkdirAll(tmp, 0o755); err != nil {
		return "", err
	}
	for _, f := range info.Files {
		dst := filepath.Join(tmp, filepath.FromSlash(f.Name))
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return "", err
		}
		if err := unpack(f, dst); err != nil {
			os.RemoveAll(tmp)
			return "", fmt.Errorf("unpack %s: %w", f.Name, err)
		}
		if f.Extract != "" {
			if err := extractTar(dst, filepath.Join(tmp, f.Extract)); err != nil {
				os.RemoveAll(tmp)
				return "", fmt.Errorf("extract %s: %w", f.Name, err)
			}
			os.Remove(dst)
		}
	}
	if err := os.WriteFile(filepath.Join(tmp, "payload.json"), raw, 0o644); err != nil {
		os.RemoveAll(tmp)
		return "", err
	}
	if err := os.RemoveAll(dir); err != nil {
		os.RemoveAll(tmp)
		return "", fmt.Errorf("replace old payload (is an engine of this version still running? run stop): %w", err)
	}
	if err := os.Rename(tmp, dir); err != nil {
		os.RemoveAll(tmp)
		return "", err
	}
	fmt.Fprintf(os.Stderr, "podman-portable: unpacked in %.1f s\n", time.Since(began).Seconds())
	return dir, nil
}

// removeOldVersions runs after a new engine answers (so a folder of an older engine that was still running at an earlier unpack
// is cleaned at the next start): under the unpack lock it removes the folders of other versions that no running engine uses.
// The zip build has no unpacked versions and does nothing.
func removeOldVersions(home string) {
	if _, _, err := embeddedInfo(); err != nil {
		return
	}
	release, err := lockFile(filepath.Join(home, "unpack.lock"), 15*time.Minute)
	if err != nil {
		return
	}
	defer release()
	for _, d := range cleanOldVersions(home, versionDir(), runningVersionDirs(home)...) {
		fmt.Fprintf(os.Stderr, "podman-portable: removed the old version folder %s\n", d)
	}
}

// runningVersionDirs names the folder below home that the running engine's runsc lives in (empty when none runs).
func runningVersionDirs(home string) []string {
	s := newInstance(home).running()
	if s == nil {
		return nil
	}
	var keep []string
	if rel, err := filepath.Rel(home, s.Runsc); err == nil && !strings.HasPrefix(rel, "..") {
		keep = append(keep, strings.Split(filepath.ToSlash(rel), "/")[0])
	}
	// The version name too: a state without a usable path must not let its folder go.
	return append(keep, unsafeName.ReplaceAllString(s.Version, "_"))
}

// cleanOldVersions removes, under the unpack lock, the sibling folders of the current version that hold a payload.json
// (earlier versions) and stale *.unpack folders, so an upgrade does not leave about 1 GB behind. It never touches
// instances, bin or unpack.lock, nor a folder in keep (the version a running engine uses: on Linux deleting a live root
// succeeds, so a failed delete cannot be the guard). It returns the names removed.
func cleanOldVersions(home, current string, keep ...string) []string {
	es, err := os.ReadDir(home)
	if err != nil {
		return nil
	}
	var removed []string
	for _, e := range es {
		n := e.Name()
		if !e.IsDir() || n == current || n == "instances" || n == "bin" || n == "unpack.lock" {
			continue
		}
		skip := false
		for _, k := range keep {
			skip = skip || k == n || k+".unpack" == n
		}
		if skip {
			continue
		}
		_, hasPayload := os.Stat(filepath.Join(home, n, "payload.json"))
		if !strings.HasSuffix(n, ".unpack") && hasPayload != nil {
			continue
		}
		if os.RemoveAll(filepath.Join(home, n)) == nil {
			removed = append(removed, n)
		}
	}
	return removed
}

// besidePayload is the zip layout: the payload files next to the exe.
func besidePayload() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	dir := filepath.Dir(exe)
	raw, err := os.ReadFile(filepath.Join(dir, "payload.json"))
	if err != nil {
		return "", fmt.Errorf("this build carries no payload and %s has none beside it", dir)
	}
	var info payloadInfo
	if err := json.Unmarshal(raw, &info); err != nil {
		return "", err
	}
	if !payloadPresent(dir, raw, &info) {
		return "", fmt.Errorf("the files beside %s do not match payload.json", exe)
	}
	return dir, nil
}

func payloadPresent(dir string, raw []byte, info *payloadInfo) bool {
	have, err := os.ReadFile(filepath.Join(dir, "payload.json"))
	if err != nil || !bytes.Equal(have, raw) {
		return false
	}
	for _, f := range info.Files {
		if f.Extract != "" {
			if st, err := os.Stat(filepath.Join(dir, f.Extract)); err != nil || !st.IsDir() {
				return false
			}
			continue
		}
		st, err := os.Stat(filepath.Join(dir, filepath.FromSlash(f.Name)))
		if err != nil || st.Size() != f.Size {
			return false
		}
	}
	return true
}

// unpack decompresses assets/<name>.zst to dst and checks size and SHA-256 against payload.json.
func unpack(f payloadFile, dst string) error {
	in, err := assets.Open(f.asset())
	if err != nil {
		return err
	}
	defer in.Close()
	dec, err := zstd.NewReader(in)
	if err != nil {
		return err
	}
	defer dec.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o755)
	if err != nil {
		return err
	}
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(out, h), dec)
	if cerr := out.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	if n != f.Size || !strings.EqualFold(hex.EncodeToString(h.Sum(nil)), f.SHA256) {
		return fmt.Errorf("size or hash mismatch (%d bytes)", n)
	}
	return nil
}
