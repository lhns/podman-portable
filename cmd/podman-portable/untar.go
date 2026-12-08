package main

import (
	"archive/tar"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// extractTar unpacks the tar at src into dst as the current user: owners are not restored (inside the rootless sandbox the
// user is root), directories and files keep their mode plus owner read/write (and search) so that removing the tree works,
// device nodes and FIFOs are skipped (the sandbox makes its own /dev).
func extractTar(src, dst string) error {
	f, err := os.Open(src)
	if err != nil {
		return err
	}
	defer f.Close()
	if err := os.MkdirAll(dst, 0o755); err != nil {
		return err
	}
	root := filepath.Clean(dst) + string(filepath.Separator)
	inside := func(rel string) (string, error) {
		p := filepath.Join(dst, filepath.FromSlash(rel))
		if p+string(filepath.Separator) != root && !strings.HasPrefix(p, root) {
			return "", fmt.Errorf("tar entry %q leaves the target folder", rel)
		}
		return p, nil
	}
	// An earlier entry may have created a symlink; writing through it would leave dst. Absolute targets stay allowed (the rootfs
	// has /bin -> /usr/bin), so the check is on the path: no component below dst may be a link.
	noLinks := func(p string, includeLast bool) error {
		rel, err := filepath.Rel(dst, p)
		if err != nil {
			return err
		}
		parts := strings.Split(rel, string(filepath.Separator))
		if !includeLast {
			parts = parts[:len(parts)-1]
		}
		cur := dst
		for _, part := range parts {
			if part == "." {
				continue
			}
			cur = filepath.Join(cur, part)
			fi, err := os.Lstat(cur)
			if err != nil {
				return nil // missing: nothing below it exists either
			}
			if fi.Mode()&os.ModeSymlink != 0 {
				return fmt.Errorf("tar entry %q goes through the link %s", rel, cur)
			}
		}
		return nil
	}
	tr := tar.NewReader(f)
	for {
		h, err := tr.Next()
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
		p, err := inside(h.Name)
		if err != nil {
			return err
		}
		if err := noLinks(p, h.Typeflag == tar.TypeDir); err != nil {
			return err
		}
		mode := h.FileInfo().Mode()
		switch h.Typeflag {
		case tar.TypeDir:
			if err := os.MkdirAll(p, 0o755); err != nil {
				return err
			}
			if err := os.Chmod(p, mode|0o700); err != nil {
				return err
			}
		case tar.TypeReg:
			if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
				return err
			}
			os.Remove(p)
			out, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0o600)
			if err != nil {
				return err
			}
			_, err = io.Copy(out, tr)
			if cerr := out.Close(); err == nil {
				err = cerr
			}
			if err != nil {
				return err
			}
			if err := os.Chmod(p, mode|0o600); err != nil {
				return err
			}
		case tar.TypeSymlink:
			if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
				return err
			}
			os.Remove(p)
			if err := os.Symlink(h.Linkname, p); err != nil {
				return err
			}
		case tar.TypeLink:
			target, err := inside(h.Linkname)
			if err != nil {
				return err
			}
			if err := noLinks(target, false); err != nil {
				return err
			}
			if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
				return err
			}
			os.Remove(p)
			if err := os.Link(target, p); err != nil {
				return err
			}
		}
	}
}
