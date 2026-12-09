package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
)

// installRecord is what `install` leaves in <home>/installed.json so that uninstall removes exactly that.
type installRecord struct {
	Bin       string   `json:"bin"`
	Files     []string `json:"files"`
	PathAdded bool     `json:"pathAdded"`
}

func loadInstalled(home string) *installRecord {
	raw, err := os.ReadFile(filepath.Join(home, "installed.json"))
	if err != nil {
		return nil
	}
	var r installRecord
	if json.Unmarshal(raw, &r) != nil {
		return nil
	}
	return &r
}

// whereElse lists the files called name on PATH outside dir.
func whereElse(name, dir string) []string {
	var out []string
	for _, d := range filepath.SplitList(os.Getenv("PATH")) {
		if d == "" || filepath.Clean(d) == filepath.Clean(dir) {
			continue
		}
		p := filepath.Join(d, name+exeSuffix)
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			out = append(out, p)
		}
	}
	return out
}

// cmdInstall is opt-in: it puts podman-portable, podman and docker (this binary under three names) in a folder on the
// user's PATH, so that `podman ...` and `docker ...` use the user's engine.
func cmdInstall(home string, o *options) (int, error) {
	if _, _, err := embeddedInfo(); err != nil {
		return 1, fmt.Errorf("install needs the single-file build, which carries the clients; the zip build does not")
	}
	self, err := os.Executable()
	if err != nil {
		return 1, err
	}
	bin := installBinDir(home)
	rec := loadInstalled(home)
	ours := func(p string) bool {
		if rec != nil {
			for _, f := range rec.Files {
				if f == p {
					return true
				}
			}
		}
		return false
	}
	mainExe := filepath.Join(bin, "podman-portable"+exeSuffix)
	files := []string{mainExe}
	for _, n := range []string{"podman", "docker"} {
		p := filepath.Join(bin, n+exeSuffix)
		if _, err := os.Lstat(p); err == nil && !ours(p) && !o.force {
			return 1, fmt.Errorf("%s exists and was not made by podman-portable; remove it or pass --force", p)
		}
		files = append(files, p)
		for _, w := range whereElse(n, bin) {
			fmt.Printf("podman-portable: %s is also on PATH at %s; the one in %s wins where %s comes first\n", n, w, bin, bin)
		}
	}
	if err := os.MkdirAll(bin, 0o755); err != nil {
		return 1, err
	}
	if err := placeShims(self, files); err != nil {
		return 1, err
	}
	added, err := pathAdd(bin)
	if err != nil {
		fmt.Printf("podman-portable: could not update the user PATH (%v); add %s to it yourself\n", err, bin)
	}
	// On a fresh Linux user home does not exist yet; only start creates it.
	if err := os.MkdirAll(home, 0o755); err != nil {
		return 1, err
	}
	sj, _ := json.Marshal(installRecord{Bin: bin, Files: files, PathAdded: added})
	if err := os.WriteFile(filepath.Join(home, "installed.json"), sj, 0o644); err != nil {
		return 1, err
	}
	fmt.Printf("podman-portable: installed %s, podman and docker in %s\n", filepath.Base(mainExe), bin)
	fmt.Println("  `podman ...` and `docker ...` now use your podman-portable engine and start it when needed (docker compose works too).")
	fmt.Println("  Open a new terminal for the PATH change. `podman-portable uninstall` removes them again.")
	return 0, nil
}

// placeShims puts this exe at files[0] (the installed podman-portable) unless it is that file, and the other names beside it as
// links or copies of it.
func placeShims(self string, files []string) error {
	mainExe := files[0]
	if cur, err := os.Stat(self); err == nil {
		if have, err := os.Stat(mainExe); err != nil || !os.SameFile(cur, have) {
			if err := copyFile(self, mainExe, 0o755); err != nil {
				return fmt.Errorf("copy to %s: %w", mainExe, err)
			}
		}
	}
	for _, p := range files[1:] {
		os.Remove(p)
		if err := placeAlias(mainExe, p); err != nil {
			return err
		}
	}
	return nil
}

// removeInstalled undoes install: the three names and the PATH entry. A file that is in use (the running exe) stays and is reported.
func removeInstalled(home string) {
	rec := loadInstalled(home)
	if rec == nil {
		return
	}
	for _, f := range rec.Files {
		if err := os.Remove(f); err != nil && !os.IsNotExist(err) {
			fmt.Printf("could not remove %s (%v); delete it yourself\n", f, err)
		} else {
			fmt.Println("removing", f)
		}
	}
	if rec.PathAdded {
		pathRemove(rec.Bin)
	}
	os.Remove(rec.Bin)
	os.Remove(filepath.Join(home, "installed.json"))
}
