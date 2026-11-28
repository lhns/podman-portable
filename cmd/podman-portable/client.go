package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// quiet suppresses the launcher's own progress lines (the unpack messages) while a client call starts the engine.
var quiet bool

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

// runClient runs the embedded stock client (podman or docker) against the user's engine, starting the engine first when it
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
	in := newInstance(home)
	s := in.running()
	if s == nil {
		fmt.Fprintln(os.Stderr, "podman-portable: starting the engine (the first start unpacks about 1 GB and takes about a minute)")
		driver := "overlay"
		if b, err := os.ReadFile(in.path("driver")); err == nil && strings.TrimSpace(string(b)) != "" {
			driver = strings.TrimSpace(string(b))
		}
		quiet = true
		saved := os.Stdout
		if null, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0); err == nil {
			os.Stdout = null
		}
		rc, err := cmdStart(home, &options{driver: driver, timeout: 300})
		os.Stdout = saved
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
	quiet = true
	payload, err := ensurePayload(home)
	if err != nil {
		return fail(err)
	}
	path := filepath.Join(payload, "clients", tool+exeSuffix)
	if _, err := os.Stat(path); err != nil {
		return fail(fmt.Errorf("this build carries no %s client (%s)", tool, path))
	}
	podmanHost, dockerHost := clientEndpoints(s)
	env := os.Environ()
	if tool == "podman" {
		env = setenv(setenv(env, "CONTAINER_HOST", podmanHost), "CONTAINER_CONNECTION", "")
	} else {
		cfg, err := ensureDockerConfig(home, payload)
		if err != nil {
			return fail(err)
		}
		env = setenv(setenv(setenv(env, "DOCKER_HOST", dockerHost), "DOCKER_CONTEXT", ""), "DOCKER_CONFIG", cfg)
	}
	return execClient(path, tool, args, env)
}

// ensureDockerConfig makes the launcher's own Docker config folder, which holds the compose plugin, so that `docker compose`
// works without touching the user's ~/.docker. It is used for the calls of this launcher only.
func ensureDockerConfig(home, payload string) (string, error) {
	cfg := filepath.Join(home, "dockercfg")
	plugins := filepath.Join(cfg, "cli-plugins")
	if err := os.MkdirAll(plugins, 0o755); err != nil {
		return "", err
	}
	src := filepath.Join(payload, "clients", "docker-compose"+exeSuffix)
	dst := filepath.Join(plugins, "docker-compose"+exeSuffix)
	a, errA := os.Stat(src)
	b, errB := os.Stat(dst)
	if errA != nil {
		return "", fmt.Errorf("this build carries no compose plugin (%s)", src)
	}
	if errB != nil || a.Size() != b.Size() {
		if err := copyFile(src, dst, 0o755); err != nil {
			return "", err
		}
	}
	return cfg, nil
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
	return os.Rename(tmp, dst)
}
