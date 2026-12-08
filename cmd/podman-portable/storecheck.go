package main

import (
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// Store check (ADR 0016, ADR 0019). v0.5 and v0.6 could leave a half-removed layer behind, and a Windows Temp cleaner can delete
// the files of image layers while the engine is stopped. Podman's own full check, with repair, removes the images such layers
// belong to. It runs when the marker is missing and when a layer folder changed from outside since the last check.
const storeCheckMarker = "store-check-v1"

// storeCheck runs the check over the engine socket sock (on Linux the supervisor's, not in.sock) when needed; it never fails the
// start. The marker is rewritten after every check that finished (its mtime is the stamp of the scan), so a failed one runs
// again on the next start.
func storeCheck(in *instance, sock string) {
	marker := in.path(storeCheckMarker)
	st, err := os.Stat(marker)
	if err == nil && !imageLayersChangedSince(in.path("storage", "storage"), st.ModTime()) {
		return
	}
	lines, err := runStoreCheck(sock)
	if err != nil {
		fmt.Fprintf(os.Stderr, "podman-portable: warning: the image store check failed (%v); it runs again on the next start\n", err)
		return
	}
	for _, l := range lines {
		fmt.Fprintln(os.Stderr, l)
	}
	os.WriteFile(marker, []byte("done\n"), 0o644)
}

// imageLayersChangedSince reports whether an image layer's folders were changed from outside: a directory under
// overlay/<id>/diff with a write time later than both the marker (stamp) and the layer's link file (its creation). Deleting a
// file bumps its directory's write time, and only directories are statted. Container layers are skipped (the engine changes
// them), as are volatile ones.
func imageLayersChangedSince(store string, stamp time.Time) bool {
	skip := map[string]bool{}
	var cs []struct{ Layer string }
	readJSON(filepath.Join(store, "overlay-containers", "containers.json"), &cs)
	for _, c := range cs {
		skip[c.Layer] = true
	}
	var vs []struct{ ID string }
	readJSON(filepath.Join(store, "overlay-layers", "volatile-layers.json"), &vs)
	for _, v := range vs {
		skip[v.ID] = true
	}
	var ls []struct{ ID string }
	readJSON(filepath.Join(store, "overlay-layers", "layers.json"), &ls)
	for _, l := range ls {
		if skip[l.ID] || strings.ContainsAny(l.ID, `/\`) {
			continue
		}
		base := stamp
		if st, err := os.Stat(filepath.Join(store, "overlay", l.ID, "link")); err == nil && st.ModTime().After(base) {
			base = st.ModTime()
		}
		changed := false
		filepath.WalkDir(filepath.Join(store, "overlay", l.ID, "diff"), func(p string, d fs.DirEntry, err error) error {
			if err != nil || !d.IsDir() {
				return nil
			}
			// Lstat, not d.Info: on Windows the listing carries the time NTFS copies into the parent folder, which a delete updates
			// only later; Lstat opens the folder and reads its own time.
			if fi, err := os.Lstat(p); err == nil && fi.ModTime().After(base) {
				changed = true
				return fs.SkipAll
			}
			return nil
		})
		if changed {
			return true
		}
	}
	return false
}

func readJSON(path string, v any) {
	if b, err := os.ReadFile(path); err == nil {
		json.Unmarshal(b, v)
	}
}

// inTempDir reports whether dir is tmp or lies below it (cleaned absolute paths, case-insensitive, on a path-segment boundary).
func inTempDir(dir, tmp string) bool {
	d, t := strings.ToLower(filepath.Clean(dir)), strings.ToLower(filepath.Clean(tmp))
	if t == "." || !filepath.IsAbs(d) || !filepath.IsAbs(t) {
		return false
	}
	return d == t || strings.HasPrefix(d, strings.TrimRight(t, `/\`)+string(filepath.Separator))
}

// warnIfInTemp prints one line when the data folder is under Temp, where a cleaner that deletes by last-access age can remove image files.
func warnIfInTemp(data string) {
	if abs, err := filepath.Abs(data); err == nil && inTempDir(abs, os.TempDir()) {
		fmt.Fprintf(os.Stderr, "podman-portable: warning: the data folder %s is inside the Temp folder; Windows cleanup can delete image files there. Use a folder outside Temp (see README).\n", abs)
	}
}

func runStoreCheck(sock string) ([]string, error) {
	// repair removes damaged images only (repair_lossy would remove containers); the full check reads every layer, so it may take minutes.
	req, err := http.NewRequest(http.MethodPost, "http://engine/v6.2.0/libpod/system/check?repair=true", nil)
	if err != nil {
		return nil, err
	}
	r, err := engineClient(sock, 15*time.Minute).Do(req)
	if err != nil {
		return nil, err
	}
	defer r.Body.Close()
	body, err := io.ReadAll(r.Body)
	if err != nil {
		return nil, err
	}
	if r.StatusCode != 200 {
		return nil, fmt.Errorf("the engine answered %s", r.Status)
	}
	return storeCheckLines(body)
}

// storeCheckLines turns the check's report into the lines to print: one per removed image, or a summary when only layers went.
func storeCheckLines(body []byte) ([]string, error) {
	var rep struct {
		RemovedLayers []string
		RemovedImages map[string][]string
	}
	if err := json.Unmarshal(body, &rep); err != nil {
		return nil, err
	}
	var out []string
	for id, names := range rep.RemovedImages {
		what := strings.Join(names, ", ")
		if what == "" {
			what = id
			if len(what) > 12 {
				what = what[:12]
			}
		}
		out = append(out, fmt.Sprintf("podman-portable: removed damaged image %s (files of it were missing; pull it again)", what))
	}
	sort.Strings(out)
	if len(out) == 0 && len(rep.RemovedLayers) > 0 {
		out = append(out, fmt.Sprintf("podman-portable: removed %d damaged layers (files of them were missing; pull the images again)", len(rep.RemovedLayers)))
	}
	return out, nil
}
