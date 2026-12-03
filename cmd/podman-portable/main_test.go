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

// --disk-reserve takes "" or a non-negative integer of MiB; "" is 256 MiB, 0 is off.
func TestCheckDiskReserve(t *testing.T) {
	for _, ok := range []string{"", "0", "256", "1024"} {
		if err := checkDiskReserve(ok); err != nil {
			t.Errorf("--disk-reserve %q: %v", ok, err)
		}
	}
	for _, bad := range []string{"-1", "1.5", "abc", "1G", " 5", "+5", "007"} {
		if checkDiskReserve(bad) == nil {
			t.Errorf("--disk-reserve %q was accepted", bad)
		}
	}
	if reserveBytes("") != 256<<20 || reserveBytes("0") != 0 || reserveBytes("3") != 3<<20 {
		t.Errorf("reserveBytes: %d %d %d", reserveBytes(""), reserveBytes("0"), reserveBytes("3"))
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
