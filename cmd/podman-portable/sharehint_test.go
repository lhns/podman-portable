package main

import (
	"strings"
	"testing"
)

func TestShareHints(t *testing.T) {
	log := `time="2026-12-03T10:00:00Z" level=info msg="Request Failed(Internal Server Error): statfs /mnt/c/Users/u/outside: no such file or directory"
time="2026-12-03T10:00:01Z" level=info msg="Request Failed(Internal Server Error): statfs /mnt/c/Users/u/outside: no such file or directory"
time="2026-12-03T10:00:02Z" level=info msg="Request Failed(Internal Server Error): statfs /mnt/c/wl/share/missing: no such file or directory"
time="2026-12-03T10:00:03Z" level=info msg="Request Failed(Not Found): no container with ID or name \"x\" found: no such container"
time="2026-12-03T10:00:04Z" level=info msg="Request Failed(Internal Server Error): statfs /mnt/d: no such file or directory"`
	h := shareHints(log, `C:\WL\Share\`)
	if len(h) != 2 {
		t.Fatalf("want 2 hints (outside once, drive root; none inside the share), got %q", h)
	}
	if !strings.Contains(h[0], `C:\Users\u\outside cannot be bound`) || !strings.Contains(h[0], `outside the shared folder C:\WL\Share\`) {
		t.Errorf("hint 0: %s", h[0])
	}
	if !strings.Contains(h[1], `D:\ cannot be bound`) {
		t.Errorf("hint 1: %s", h[1])
	}
	if h := shareHints(log, ""); len(h) != 3 || !strings.Contains(h[0], "without a shared folder") {
		t.Errorf("no share: %q", h)
	}
	if h := shareHints("level=info msg=\"Request Failed(Not Found): no such container\"", `C:\s`); len(h) != 0 {
		t.Errorf("unrelated failure gave hints: %q", h)
	}
	// A share whose name is a prefix of the source's parent is not its parent.
	if h := shareHints("statfs /mnt/c/sharex/a: no such file or directory", `C:\share`); len(h) != 1 {
		t.Errorf("prefix: %q", h)
	}
}
