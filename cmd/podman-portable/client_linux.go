package main

import (
	"fmt"
	"os"
	"path/filepath"
	"syscall"
)

const exeSuffix = ""

func clientEndpoints(s *engineState) (podman, docker string) {
	return "unix://" + s.Sock, "unix://" + s.Sock
}

// execClient replaces this process with the client: stdin, TTY, signals and the exit code are the client's own.
func execClient(path, name string, args, env []string) int {
	err := syscall.Exec(path, append([]string{name}, args...), env)
	fmt.Fprintln(os.Stderr, "podman-portable:", err)
	return 127
}

func installBinDir(string) string {
	h, err := os.UserHomeDir()
	if err != nil {
		h = "."
	}
	return filepath.Join(h, ".local", "bin")
}

func placeAlias(target, dst string) error { return os.Symlink(filepath.Base(target), dst) }

// pathAdd cannot change the PATH of future shells on Linux; it says what to do when the folder is not on it.
func pathAdd(dir string) (bool, error) {
	for _, d := range filepath.SplitList(os.Getenv("PATH")) {
		if filepath.Clean(d) == filepath.Clean(dir) {
			return false, nil
		}
	}
	fmt.Printf("podman-portable: %s is not on your PATH; add it to your shell profile (export PATH=\"%s:$PATH\")\n", dir, dir)
	return false, nil
}

func pathRemove(string) {}
