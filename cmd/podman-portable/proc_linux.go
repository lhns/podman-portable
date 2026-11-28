package main

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// homeDir is $XDG_DATA_HOME/podman-portable (default ~/.local/share/podman-portable): unpacked payloads (one folder per
// version) and the data folder.
func homeDir() (string, error) {
	base := os.Getenv("XDG_DATA_HOME")
	if base == "" || !filepath.IsAbs(base) {
		h, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		base = filepath.Join(h, ".local", "share")
	}
	return filepath.Join(base, "podman-portable"), nil
}

// detach makes the child outlive this process and its terminal: its own session.
func detach(c *exec.Cmd) { c.SysProcAttr = &syscall.SysProcAttr{Setsid: true} }

// isRunsc reports whether pid is a live engine supervisor of this launcher (our hidden __serve command); a zombie or a
// reused pid of another program does not count. The name is shared with the Windows code, where the engine process is runsc.exe.
func isRunsc(pid int) bool {
	if pid <= 0 {
		return false
	}
	stat, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return false
	}
	if i := strings.LastIndexByte(string(stat), ')'); i >= 0 && len(stat) > i+2 && stat[i+2] == 'Z' {
		return false
	}
	cmdline, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", pid))
	return err == nil && strings.Contains(string(cmdline), "__serve")
}

// waitExit waits until the supervisor pid has exited; false on timeout.
func waitExit(pid int, d time.Duration) bool {
	for deadline := time.Now().Add(d); time.Now().Before(deadline); time.Sleep(200 * time.Millisecond) {
		if !isRunsc(pid) {
			return true
		}
	}
	return !isRunsc(pid)
}

// lockFile takes an exclusive flock on path (created if missing), waiting up to wait; the lock ends with release or the process.
func lockFile(path string, wait time.Duration) (release func(), err error) {
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	deadline := time.Now().Add(wait)
	for {
		err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() { syscall.Flock(int(f.Fd()), syscall.LOCK_UN); f.Close() }, nil
		}
		if time.Now().After(deadline) {
			f.Close()
			return nil, fmt.Errorf("another podman-portable command holds %s: %w", path, err)
		}
		time.Sleep(200 * time.Millisecond)
	}
}

// lockHeld reports whether some process holds the flock on path.
func lockHeld(path string) bool {
	release, err := lockFile(path, 0)
	if err != nil {
		return true
	}
	release()
	return false
}

// userLock serializes the starts of this user (any copy of the launcher): a flock in the data folder.
func userLock(dir string, wait time.Duration) (release func(), err error) {
	release, err = lockFile(filepath.Join(dir, "start.lock"), wait)
	if err != nil {
		return nil, fmt.Errorf("another podman-portable start of this user did not finish within %s", wait)
	}
	return release, nil
}

// freePort returns a free TCP port of 127.0.0.1.
func freePort() (int, error) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port, nil
}

// removeAll deletes a tree whose folders the sandbox may have made unreadable or read-only.
func removeAll(path string) error {
	filepath.WalkDir(path, func(p string, d os.DirEntry, err error) error {
		if d != nil && d.IsDir() {
			os.Chmod(p, 0o700)
		}
		return nil
	})
	return os.RemoveAll(path)
}
