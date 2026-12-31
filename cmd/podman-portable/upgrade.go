package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Upgrades (ADR 0009). The new exe the user downloaded brings its own payload; `upgrade`, and `start` from a newer exe when no
// container runs, stop the old engine with the runsc recorded in engine.json and start this version with the recorded options.

// stateVersion is the version recorded in engine.json: this launcher's, except when an upgrade puts the old engine back.
func stateVersion(o *options) string {
	if o.stateVersion != "" {
		return o.stateVersion
	}
	return version
}

// parseVersion reads a release version (v1.2.3, optionally with a -pre-release suffix). A dev-... build or anything else is not a release.
func parseVersion(v string) (core [3]int, pre string, ok bool) {
	v = strings.TrimPrefix(v, "v")
	if i := strings.IndexByte(v, '+'); i >= 0 {
		v = v[:i]
	}
	if i := strings.IndexByte(v, '-'); i >= 0 {
		v, pre = v[:i], v[i+1:]
	}
	parts := strings.Split(v, ".")
	if len(parts) != 3 {
		return core, "", false
	}
	for i, p := range parts {
		n, err := strconv.Atoi(p)
		if err != nil || n < 0 {
			return core, "", false
		}
		core[i] = n
	}
	return core, pre, true
}

// newerVersion reports whether release version a is strictly newer than b. It is false when either is not a release (dev-...).
func newerVersion(a, b string) bool {
	ca, pa, ok := parseVersion(a)
	if !ok {
		return false
	}
	cb, pb, ok := parseVersion(b)
	if !ok {
		return false
	}
	if ca != cb {
		for i := range ca {
			if ca[i] != cb[i] {
				return ca[i] > cb[i]
			}
		}
	}
	// Same numbers: a release is newer than its own pre-release.
	return pa == "" && pb != ""
}

// engineClient talks to the engine's API on its unix socket (the relay to the sandbox).
func engineClient(sock string, timeout time.Duration) *http.Client {
	return &http.Client{Timeout: timeout, Transport: &http.Transport{
		DisableKeepAlives: true,
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", sock)
		}}}
}

// runningContainers asks the engine which containers run, as "name (image)" lines.
func runningContainers(sock string) ([]string, error) {
	r, err := engineClient(sock, 20*time.Second).Get("http://engine/containers/json")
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
	var list []struct {
		ID    string
		Names []string
		Image string
	}
	if err := json.Unmarshal(body, &list); err != nil {
		return nil, err
	}
	var out []string
	for _, c := range list {
		name := c.ID
		if len(c.Names) > 0 {
			name = strings.TrimPrefix(c.Names[0], "/")
		} else if len(name) > 12 {
			name = name[:12]
		}
		out = append(out, fmt.Sprintf("%s (%s)", name, c.Image))
	}
	return out, nil
}

// startOrAttach is `start` meeting a running engine, with the user lock held. The same version, an older exe or a dev build only
// attach. A strictly newer exe upgrades when no container runs, and otherwise refuses and says why.
func startOrAttach(home string, in *instance, s *engineState, o *options) (int, error) {
	if !newerVersion(version, s.Version) {
		attach(in, s)
		removeOldVersions(home)
		return 0, nil
	}
	list, err := runningContainers(s.Sock)
	if err != nil {
		return 1, fmt.Errorf("the engine runs version %s and this is the newer %s, but the engine did not say which containers run (%v); `podman-portable upgrade` upgrades anyway and stops them", s.Version, version, err)
	}
	if len(list) > 0 {
		return 1, fmt.Errorf("the engine runs version %s and this is the newer %s, but %d containers run:\n  %s\nan upgrade stops them. Stop them yourself, or run `podman-portable upgrade` to stop the engine and start the new version", s.Version, version, len(list), strings.Join(list, "\n  "))
	}
	fmt.Printf("podman-portable: upgrading the %s from %s to %s (no container runs)\n", in.engineNoun(), s.Version, version)
	return upgradeEngine(home, in, s, o.timeout)
}

// natDNSOf is the upstream DNS server recorded in the engine's runsc flags (Linux), "" when there is none.
func natDNSOf(flags []string) string {
	for _, f := range flags {
		if v, ok := strings.CutPrefix(f, "--nat-dns="); ok {
			return v
		}
	}
	return ""
}

// upgradeEngine replaces the running engine s by this version, with the user lock held: stop it with its recorded runsc, start this
// version with the recorded options, wait until it answers. When the new engine does not answer, the old one is started again
// from its own runsc, spec and flags. On success it refreshes the installed shims and removes the old version folder.
func upgradeEngine(home string, in *instance, s *engineState, timeout int) (int, error) {
	if timeout <= 0 {
		timeout = 300
	}
	payload, err := ensurePayload(home)
	if err != nil {
		return 1, err
	}
	oldSpec, _ := os.ReadFile(filepath.Join(in.path("bundle"), "config.json"))
	fmt.Printf("podman-portable: stopping the %s of version %s\n", in.engineNoun(), s.Version)
	stopEngine(in, s)
	if in.running() != nil {
		return 1, fmt.Errorf("the old %s did not stop", in.engineNoun())
	}
	next := &options{share: s.Share, shareHandles: s.ShareHandles, diskReserve: s.DiskReserve, textCache: s.TextCache, driver: s.Driver, timeout: timeout, natDNS: natDNSOf(s.Flags), payloadDir: payload}
	rc, err := startEngine(home, in, next)
	if err == nil && rc == 0 {
		if in.name == instDefault {
			refreshShims(home) // once per upgrade run: cmdUpgrade does it for the others
		}
		fmt.Printf("podman-portable: upgraded the %s from %s to %s\n", in.engineNoun(), s.Version, version)
		return 0, nil
	}
	fmt.Printf("podman-portable: the new %s did not come up (%v); starting version %s again\n", in.engineNoun(), err, s.Version)
	back := &options{share: s.Share, shareHandles: s.ShareHandles, diskReserve: s.DiskReserve, textCache: s.TextCache, driver: s.Driver, timeout: timeout, payloadDir: filepath.Dir(s.Runsc), spec: oldSpec, flags: s.Flags, stateVersion: s.Version}
	if oldSpec == nil {
		return 1, fmt.Errorf("upgrade failed and the old engine's bundle is gone, so it was not restarted; run `podman-portable start`: %v", err)
	}
	if rc2, err2 := startEngine(home, in, back); err2 != nil || rc2 != 0 {
		if err2 == nil {
			err2 = fmt.Errorf("exit code %d", rc2)
		}
		return 1, fmt.Errorf("upgrade failed (%v) and version %s did not start again either (%v)", err, s.Version, err2)
	}
	return 1, fmt.Errorf("upgrade failed (%v); the %s of version %s runs again", err, in.engineNoun(), s.Version)
}

// cmdUpgrade is `podman-portable upgrade`: unpack this version, replace each running engine of another version by it (default
// first, each under its own user lock), refresh the installed shims and clean old version folders. A failure of one instance
// does not stop the others; the first one is returned.
func cmdUpgrade(home string, o *options) (int, error) {
	rc, err := 0, error(nil)
	for _, name := range instanceNames {
		r, e := upgradeInstance(home, newInstance(home, name), o)
		if rc == 0 && err == nil {
			rc, err = r, e
		}
	}
	return rc, err
}

func upgradeInstance(home string, in *instance, o *options) (int, error) {
	release, err := userLockFor(in)
	if err != nil {
		return 1, err
	}
	defer release()
	if _, err := ensurePayload(home); err != nil {
		return 1, err
	}
	s := in.running()
	if in.name != instDefault {
		// Only a running instance is touched; the default one also reports and refreshes below.
		if s == nil || s.Version == version {
			return 0, nil
		}
		return upgradeEngine(home, in, s, o.timeout)
	}
	switch {
	case s == nil:
		fmt.Printf("podman-portable: no engine runs; version %s is unpacked, the next start uses it\n", version)
	case s.Version == version:
		fmt.Printf("podman-portable: the engine already runs version %s\n", version)
	default:
		return upgradeEngine(home, in, s, o.timeout)
	}
	refreshShims(home)
	removeOldVersions(home)
	return 0, nil
}

// refreshShims copies this exe over the installed podman-portable, podman and docker in bin, when `install` was used.
func refreshShims(home string) {
	rec := loadInstalled(home)
	if rec == nil || len(rec.Files) == 0 {
		return
	}
	if _, _, err := embeddedInfo(); err != nil {
		return
	}
	self, err := os.Executable()
	if err != nil {
		return
	}
	if err := placeShims(self, rec.Files); err != nil {
		fmt.Printf("podman-portable: could not refresh the installed copies in %s (%v); run `podman-portable install` or close what uses them\n", rec.Bin, err)
		return
	}
	fmt.Printf("podman-portable: refreshed podman-portable, podman and docker in %s\n", rec.Bin)
}

// clientNote tells a terminal user that the engine is older than the exe they run; client calls never restart it.
func clientNote(s *engineState) {
	if !newerVersion(version, s.Version) {
		return
	}
	if st, err := os.Stderr.Stat(); err != nil || st.Mode()&os.ModeCharDevice == 0 {
		return
	}
	fmt.Fprintf(os.Stderr, "podman-portable: the engine runs version %s, this is %s; `podman-portable upgrade` upgrades it\n", s.Version, version)
}
