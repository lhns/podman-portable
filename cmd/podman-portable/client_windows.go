package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows/registry"
)

const exeSuffix = ".exe"

func clientEndpoints(s *engineState) (podman, docker string) {
	return socketURL(s.Sock), "npipe:////./pipe/" + s.Pipe
}

// execClient runs the client as a child with this process's console handles; the parent ignores Ctrl-C (the console sends it
// to the child too) and ends with the child's exit code.
func execClient(path, name string, args, env []string) int {
	cmd := exec.Command(path, args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr, cmd.Env = os.Stdin, os.Stdout, os.Stderr, env
	signal.Notify(make(chan os.Signal, 1), os.Interrupt)
	err := cmd.Run()
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		return ee.ExitCode()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "podman-portable:", err)
		return 127
	}
	return 0
}

func installBinDir(home string) string { return filepath.Join(home, "bin") }

// placeAlias makes dst a hard link of target (same volume), or a copy where links are not possible.
func placeAlias(target, dst string) error {
	if err := os.Link(target, dst); err == nil {
		return nil
	}
	return copyFile(target, dst, 0o755)
}

// pathAdd puts dir first in the user's PATH (HKCU\Environment); new terminals see it. It reports whether it changed anything.
func pathAdd(dir string) (bool, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, `Environment`, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		return false, err
	}
	defer k.Close()
	cur, _, err := k.GetStringValue("Path")
	if err != nil && err != registry.ErrNotExist {
		return false, err
	}
	for _, d := range strings.Split(cur, ";") {
		if strings.EqualFold(filepath.Clean(d), filepath.Clean(dir)) {
			return false, nil
		}
	}
	nv := dir
	if cur != "" {
		nv = dir + ";" + cur
	}
	return true, k.SetExpandStringValue("Path", nv)
}

func pathRemove(dir string) {
	k, err := registry.OpenKey(registry.CURRENT_USER, `Environment`, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		return
	}
	defer k.Close()
	cur, _, err := k.GetStringValue("Path")
	if err != nil {
		return
	}
	var keep []string
	for _, d := range strings.Split(cur, ";") {
		if d != "" && !strings.EqualFold(filepath.Clean(d), filepath.Clean(dir)) {
			keep = append(keep, d)
		}
	}
	k.SetExpandStringValue("Path", strings.Join(keep, ";"))
}
