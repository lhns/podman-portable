//go:build windows

package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/windows"
)

// detach makes the child outlive this process and this console: its own hidden console and process group.
func detach(c *exec.Cmd) {
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW | windows.CREATE_NEW_PROCESS_GROUP}
}

// isRunsc reports whether pid is a live runsc.exe (a reused pid of another program does not count).
func isRunsc(pid int) bool {
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION|windows.SYNCHRONIZE, false, uint32(pid))
	if err != nil {
		return false
	}
	defer windows.CloseHandle(h)
	if ev, _ := windows.WaitForSingleObject(h, 0); ev == windows.WAIT_OBJECT_0 {
		return false
	}
	buf := make([]uint16, windows.MAX_LONG_PATH)
	n := uint32(len(buf))
	if err := windows.QueryFullProcessImageName(h, 0, &buf[0], &n); err != nil {
		return false
	}
	return strings.EqualFold(filepath.Base(windows.UTF16ToString(buf[:n])), "runsc.exe")
}

// waitExit waits until the process pid has exited; false on timeout.
func waitExit(pid int, d time.Duration) bool {
	h, err := windows.OpenProcess(windows.SYNCHRONIZE, false, uint32(pid))
	if err != nil {
		return true
	}
	defer windows.CloseHandle(h)
	ev, _ := windows.WaitForSingleObject(h, uint32(d.Milliseconds()))
	return ev == windows.WAIT_OBJECT_0
}

// killTree ends pid and its children.
func killTree(pid int) {
	exec.Command("taskkill", "/PID", strconv.Itoa(pid), "/T", "/F").Run()
}

// restrictToUser makes dir accessible to the current user only (the engine's unix socket lives there). The user is named by
// the SID of this process's token: %USERNAME% can be changed, and on a domain machine it can name a local account instead.
func restrictToUser(dir string) error {
	sid, err := currentSID()
	if err != nil {
		return err
	}
	return exec.Command("icacls", dir, "/inheritance:r", "/grant:r", "*"+sid+":(OI)(CI)F", "/Q").Run()
}

// currentSID is the SID of the user this process runs as.
func currentSID() (string, error) {
	u, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		return "", err
	}
	return u.User.Sid.String(), nil
}

// lockFile takes an exclusive lock on path (created if missing), waiting up to wait; the lock ends with release or the process.
func lockFile(path string, wait time.Duration) (release func(), err error) {
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateFile(p, windows.GENERIC_READ|windows.GENERIC_WRITE, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, nil, windows.OPEN_ALWAYS, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, err
	}
	deadline := time.Now().Add(wait)
	for {
		ol := new(windows.Overlapped)
		err = windows.LockFileEx(h, windows.LOCKFILE_EXCLUSIVE_LOCK|windows.LOCKFILE_FAIL_IMMEDIATELY, 0, 1, 0, ol)
		if err == nil {
			return func() { windows.UnlockFileEx(h, 0, 1, 0, new(windows.Overlapped)); windows.CloseHandle(h) }, nil
		}
		if time.Now().After(deadline) {
			windows.CloseHandle(h)
			return nil, fmt.Errorf("another podman-portable command holds %s: %w", path, err)
		}
		time.Sleep(500 * time.Millisecond)
	}
}

// userLock takes the per-user named mutex of the engine (any copy of the exe, any session of the user) and waits up to wait.
// A Windows mutex belongs to the OS thread that took it and only that thread can release it, so the calling goroutine is pinned
// to its thread until release runs, which must be on the same goroutine (the callers defer it).
func userLock(wait time.Duration) (release func(), err error) {
	sid, err := currentSID()
	if err != nil {
		return nil, err
	}
	name, err := windows.UTF16PtrFromString(`Global\podman-portable-` + sid)
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateMutex(nil, false, name)
	if h == 0 {
		return nil, err
	}
	runtime.LockOSThread()
	ev, _ := windows.WaitForSingleObject(h, uint32(wait.Milliseconds()))
	if ev != windows.WAIT_OBJECT_0 && ev != windows.WAIT_ABANDONED {
		runtime.UnlockOSThread()
		windows.CloseHandle(h)
		return nil, fmt.Errorf("another podman-portable start of this user did not finish within %s", wait)
	}
	return func() { windows.ReleaseMutex(h); runtime.UnlockOSThread(); windows.CloseHandle(h) }, nil
}

// pipeExists reports whether the named pipe \\.\pipe\name exists.
func pipeExists(name string) bool {
	p, err := windows.UTF16PtrFromString(`\\.\pipe\` + name)
	if err != nil {
		return false
	}
	h, err := windows.CreateFile(p, 0, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, nil, windows.OPEN_EXISTING, 0, 0)
	if err == nil {
		windows.CloseHandle(h)
		return true
	}
	return err != windows.ERROR_FILE_NOT_FOUND && err != windows.ERROR_PATH_NOT_FOUND
}

// homeDir is %LOCALAPPDATA%\podman-portable: unpacked payloads (one folder per version) and the default data folder.
func homeDir() (string, error) {
	base := os.Getenv("LOCALAPPDATA")
	if base == "" {
		d, err := os.UserCacheDir()
		if err != nil {
			return "", err
		}
		base = d
	}
	return filepath.Join(base, "podman-portable"), nil
}

// removeAll deletes a tree (Linux needs more for trees the sandbox made read-only).
func removeAll(path string) error { return os.RemoveAll(path) }

// selfHint ends uninstall: what is left for the user to delete.
const selfHint = "delete podman-portable.exe (or the folder of the zip) yourself; it cannot remove what it runs from"

// hiddenCommand: Windows has none.
func hiddenCommand(string, []string) (int, bool) { return 0, false }
