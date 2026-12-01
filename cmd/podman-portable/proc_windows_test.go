package main

import (
	"fmt"
	"os"
	"testing"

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
