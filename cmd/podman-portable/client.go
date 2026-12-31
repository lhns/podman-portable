package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// clientTool is "podman" or "docker" when this binary was started under that name (a copy, link or symlink), else "".
func clientTool() string {
	b := strings.TrimSuffix(strings.ToLower(filepath.Base(os.Args[0])), ".exe")
	if b == "podman" || b == "docker" {
		return b
	}
	return ""
}

// setenv returns env with key set to val (val == "" removes it); keys compare case-insensitively, as on Windows.
func setenv(env []string, key, val string) []string {
	out := make([]string, 0, len(env)+1)
	for _, kv := range env {
		if k, _, _ := strings.Cut(kv, "="); !strings.EqualFold(k, key) {
			out = append(out, kv)
		}
	}
	if val != "" {
		out = append(out, key+"="+val)
	}
	return out
}

// clientPath is the embedded podman client; "docker" is Podman's docker-compatible name, as with the podman-docker package: the
// same client with the same arguments.
func clientPath(payload string) (string, error) {
	path := filepath.Join(payload, "clients", "podman"+exeSuffix)
	if _, err := os.Stat(path); err != nil {
		return "", fmt.Errorf("this build carries no podman client (%s)", path)
	}
	return path, nil
}

// clientEnv is base with the connection to engine s and the compose provider set. They go in through the environment of one
// call only; the user's own client configuration is not touched. DOCKER_HOST is what `podman compose` hands to the provider,
// so it is the engine's Docker API endpoint.
func clientEnv(base []string, payload string, s *engineState) []string {
	provider := filepath.Join(payload, "clients", "docker-compose"+exeSuffix)
	podmanHost, dockerHost := clientEndpoints(s)
	env := setenv(base, "CONTAINER_HOST", podmanHost)
	env = setenv(env, "CONTAINER_CONNECTION", "")
	env = setenv(env, "DOCKER_HOST", dockerHost)
	env = setenv(env, "PODMAN_COMPOSE_PROVIDER", provider)
	return setenv(env, "PODMAN_COMPOSE_WARNING_LOGS", "false")
}

// runClient runs the embedded stock podman client (for "podman" and for "docker") against the user's engine, starting the engine first when it
// is not running. The connection goes in through the environment of this one call only; the user's own client configuration
// is not touched. Stdout carries only the client's output.
func runClient(tool string, args []string) int {
	fail := func(err error) int {
		fmt.Fprintln(os.Stderr, "podman-portable:", err)
		return 1
	}
	home, err := homeDir()
	if err != nil {
		return fail(err)
	}
	in := newInstance(home, instDefault)
	s := in.running()
	if s != nil {
		clientNote(s)
	}
	if s == nil {
		fmt.Fprintln(os.Stderr, "podman-portable: starting the engine")
		o := autoStartOptions(in)
		saved := os.Stdout
		null, nerr := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
		if nerr == nil {
			os.Stdout = null
		}
		rc, err := cmdStart(home, in, o)
		os.Stdout = saved
		if nerr == nil {
			null.Close()
		}
		if err != nil {
			return fail(err)
		}
		if rc != 0 {
			return rc
		}
		if s = in.running(); s == nil {
			return fail(fmt.Errorf("the engine did not stay up; see %s", in.path("logs")))
		}
	}
	payload, err := ensurePayload(home)
	if err != nil {
		return fail(err)
	}
	path, err := clientPath(payload)
	if err != nil {
		return fail(err)
	}
	env := clientEnv(os.Environ(), payload, s)
	mark := engineLogMark(in)
	rc := execClient(path, "podman", args, env) // returns only on Windows (Linux execs the client)
	if rc != 0 && len(mark) > 0 {
		hints := shareHints(mark.since(), s.Share)
		if len(hints) == 0 && mayBind(args) {
			// The engine's log line can trail the reply that ended the call by a moment.
			time.Sleep(300 * time.Millisecond)
			hints = shareHints(mark.since(), s.Share)
		}
		for _, h := range hints {
			fmt.Fprintln(os.Stderr, h)
		}
	}
	return rc
}

// mayBind says whether a call can carry a bind mount (compose, -v, --volume, --mount), so a failure is worth a second look at the log.
func mayBind(args []string) bool {
	for _, a := range args {
		if a == "compose" || strings.HasPrefix(a, "-v") || strings.HasPrefix(a, "--volume") || strings.HasPrefix(a, "--mount") {
			return true
		}
	}
	return false
}

// autoStartOptions are those of the engine's last start: its storage driver, its share and the share's handles (--share-handles) the disk reserve and the text cache (--text-cache-mb), so that a client call after a stop
// or a reboot starts the engine the user started (a compose file's bind mounts need the share). A share folder that is gone
// is left out with a note.
func autoStartOptions(in *instance) *options {
	o := &options{driver: "overlay", timeout: 300}
	if d := in.setting("driver"); d != "" {
		o.driver = d
	}
	if sh := in.setting("share"); sh != "" {
		if st, err := os.Stat(sh); err == nil && st.IsDir() {
			o.share = sh
		} else {
			fmt.Fprintf(os.Stderr, "podman-portable: %s, the share of the last start, is not a folder any more; starting without a share\n", sh)
		}
	}
	o.shareHandles = in.setting("share-handles")
	o.diskReserve = in.setting("disk-reserve")
	o.textCache = in.setting("text-cache-mb")
	return o
}

// setting is the trimmed content of a one-line file in the data folder that start records (driver, share); "" when absent.
func (i *instance) setting(name string) string {
	b, _ := os.ReadFile(i.path(name))
	return strings.TrimSpace(string(b))
}

// copyFile copies src to dst through a temporary file, so a running dst is replaced or the copy fails as a whole.
func copyFile(src, dst string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp := dst + ".tmp"
	out, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, mode)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, in)
	if cerr := out.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		os.Remove(tmp)
		return err
	}
	os.Remove(dst)
	if err := os.Rename(tmp, dst); err != nil {
		os.Remove(tmp) // a full copy of the exe (about 400 MB) must not stay behind
		return err
	}
	return nil
}
