package main

import (
	"fmt"
	"os"
	"runtime"
	"testing"
	"time"

	"golang.org/x/sys/windows"
)

// pipeExists is the last guard against a second engine (see startEngine); it must see a pipe that exists.
func TestPipeExists(t *testing.T) {
	name := fmt.Sprintf("podman-portable-test-%d", os.Getpid())
	if pipeExists(name) {
		t.Fatalf("pipe %s exists before it was created", name)
	}
	p, err := windows.UTF16PtrFromString(`\\.\pipe\` + name)
	if err != nil {
		t.Fatal(err)
	}
	h, err := windows.CreateNamedPipe(p, windows.PIPE_ACCESS_DUPLEX, windows.PIPE_TYPE_BYTE, windows.PIPE_UNLIMITED_INSTANCES, 4096, 4096, 0, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer windows.CloseHandle(h)
	if !pipeExists(name) {
		t.Fatalf("pipeExists(%q) is false for a pipe that exists", name)
	}
}

// The mutex is released by the thread that took it even when the goroutine yields in between, so another thread can take it.
func TestUserLockReleasedAcrossYields(t *testing.T) {
	for i := 0; i < 20; i++ {
		release, err := userLock(5 * time.Second)
		if err != nil {
			t.Fatal(err)
		}
		for j := 0; j < 50; j++ {
			runtime.Gosched()
			time.Sleep(time.Millisecond)
		}
		release()
		done := make(chan error, 1)
		go func() {
			r, err := userLock(2 * time.Second)
			if err == nil {
				r()
			}
			done <- err
		}()
		if err := <-done; err != nil {
			t.Fatalf("round %d: the lock was not released: %v", i, err)
		}
	}
}
