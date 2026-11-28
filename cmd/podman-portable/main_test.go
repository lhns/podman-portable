package main

import (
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
