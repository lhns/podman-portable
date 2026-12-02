package main

import (
	"runtime"
	"strings"
	"testing"
)

func TestPipeNameHoldsUserAndInstance(t *testing.T) {
	p := pipeName("default")
	if !strings.HasPrefix(p, "podman-") || !strings.HasSuffix(p, "-default") || len(p) == len("podman--default") {
		t.Fatalf("pipe name %q lacks the user", p)
	}
	if strings.ContainsAny(p, `\/ `) {
		t.Fatalf("pipe name %q has characters a pipe name cannot hold", p)
	}
}

// --share-handles takes short or parked on Windows and nothing else; elsewhere it is refused.
func TestCheckShareHandles(t *testing.T) {
	if err := checkShareHandles(""); err != nil {
		t.Errorf("no --share-handles: %v", err)
	}
	for _, h := range []string{"short", "parked"} {
		if err := checkShareHandles(h); (err == nil) != (runtime.GOOS == "windows") {
			t.Errorf("--share-handles %s on %s: %v", h, runtime.GOOS, err)
		}
	}
	if checkShareHandles("open") == nil {
		t.Error("--share-handles open was accepted")
	}
}
