package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"sort"
	"strings"
	"time"
)

// Store check (ADR 0016). v0.5 and v0.6 could leave a half-removed layer behind (metadata in layers.json, no diff folder).
// Once per store, right after the engine answers, Podman's own check removes the images such layers belong to.
const storeCheckMarker = "store-check-v1"

// storeCheck runs the check once per store over the engine socket sock (on Linux the supervisor's, not in.sock); it never fails the start. The marker is written only after a check that
// finished, so a failed one runs again on the next start.
func storeCheck(in *instance, sock string) {
	marker := in.path(storeCheckMarker)
	if _, err := os.Stat(marker); err == nil {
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
		out = append(out, fmt.Sprintf("podman-portable: removed damaged image %s left by an older version (pull it again)", what))
	}
	sort.Strings(out)
	if len(out) == 0 && len(rep.RemovedLayers) > 0 {
		out = append(out, fmt.Sprintf("podman-portable: removed %d damaged layers left by an older version", len(rep.RemovedLayers)))
	}
	return out, nil
}
