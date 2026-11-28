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

	"github.com/klauspost/compress/zstd"
)

// The payload (runsc.exe and the engine image, zstd-compressed, with their hashes in payload.json) is put into assets/ by
// CI before the build (ci/pack.sh). A build without it still compiles (go vet) but cannot start an engine.
//
//go:embed assets
var assets embed.FS

// version is set by the release build (-ldflags "-X main.version=...").
var version = "dev"

type payloadFile struct {
	Name   string `json:"name"`
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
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

// homeDir is %LOCALAPPDATA%\podman-portable: unpacked payloads (one folder per version) and the default data folder.
func homeDir() (string, error) {
	base := os.Getenv("LOCALAPPDATA")
	if base == "" {
		d, err := os.UserCacheDir()
		if err != nil {
			return "", err
		}
		base = d
	}
	return filepath.Join(base, "podman-portable"), nil
}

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

// ensurePayload unpacks the embedded runsc.exe and engine image into <home>\<version> unless they are already there
// from this very payload (payload.json next to them, sizes as expected), and returns that folder.
func ensurePayload(home string) (string, *payloadInfo, error) {
	raw, info, err := embeddedInfo()
	if err != nil {
		return "", nil, err
	}
	dir := filepath.Join(home, versionDir())
	if payloadPresent(dir, raw, info) {
		return dir, info, nil
	}
	tmp := dir + ".unpack"
	if err := os.RemoveAll(tmp); err != nil {
		return "", nil, err
	}
	if err := os.MkdirAll(tmp, 0o755); err != nil {
		return "", nil, err
	}
	for _, f := range info.Files {
		fmt.Fprintf(os.Stderr, "podman-portable: unpacking %s (%.0f MB) to %s\n", f.Name, float64(f.Size)/1e6, dir)
		if err := unpack(f, filepath.Join(tmp, f.Name)); err != nil {
			os.RemoveAll(tmp)
			return "", nil, fmt.Errorf("unpack %s: %w", f.Name, err)
		}
	}
	if err := os.WriteFile(filepath.Join(tmp, "payload.json"), raw, 0o644); err != nil {
		return "", nil, err
	}
	if err := os.RemoveAll(dir); err != nil {
		return "", nil, fmt.Errorf("replace old payload (is the engine of an older build still running? run stop): %w", err)
	}
	if err := os.Rename(tmp, dir); err != nil {
		return "", nil, err
	}
	return dir, info, nil
}

func payloadPresent(dir string, raw []byte, info *payloadInfo) bool {
	have, err := os.ReadFile(filepath.Join(dir, "payload.json"))
	if err != nil || !bytes.Equal(have, raw) {
		return false
	}
	for _, f := range info.Files {
		st, err := os.Stat(filepath.Join(dir, f.Name))
		if err != nil || st.Size() != f.Size {
			return false
		}
	}
	return true
}

// unpack decompresses assets/<name>.zst to dst and checks size and SHA-256 against payload.json.
func unpack(f payloadFile, dst string) error {
	in, err := assets.Open("assets/" + f.Name + ".zst")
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
