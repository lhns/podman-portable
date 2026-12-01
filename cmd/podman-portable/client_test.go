package main

import (
	"os"
	"path/filepath"
	"testing"
)

// A client call that starts the engine uses the driver and the share of the last start; a share that is gone is left out.
func TestAutoStartOptionsFollowLastStart(t *testing.T) {
	in := newInstance(t.TempDir())
	if o := autoStartOptions(in); o.driver != "overlay" || o.share != "" {
		t.Fatalf("no recorded start: driver %q share %q, want overlay and none", o.driver, o.share)
	}
	share := t.TempDir()
	os.MkdirAll(in.data, 0o755)
	os.WriteFile(in.path("driver"), []byte("vfs"), 0o644)
	os.WriteFile(in.path("share"), []byte(share+"\n"), 0o644)
	if o := autoStartOptions(in); o.driver != "vfs" || o.share != share {
		t.Fatalf("driver %q share %q, want vfs and %s", o.driver, o.share, share)
	}
	os.WriteFile(in.path("share"), []byte(filepath.Join(share, "gone")), 0o644)
	if o := autoStartOptions(in); o.share != "" {
		t.Fatalf("share %q of a missing folder was kept", o.share)
	}
}
