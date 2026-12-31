package main

import (
	"os"
	"path/filepath"
	"testing"
)

// A client call that starts the engine uses the driver and the share of the last start; a share that is gone is left out.
func TestAutoStartOptionsFollowLastStart(t *testing.T) {
	in := newInstance(t.TempDir(), instDefault)
	if o := autoStartOptions(in); o.driver != "overlay" || o.share != "" || o.shareHandles != "" {
		t.Fatalf("no recorded start: driver %q share %q handles %q, want overlay, none and none (short)", o.driver, o.share, o.shareHandles)
	}
	share := t.TempDir()
	os.MkdirAll(in.data, 0o755)
	os.WriteFile(in.path("driver"), []byte("vfs"), 0o644)
	os.WriteFile(in.path("share"), []byte(share+"\n"), 0o644)
	os.WriteFile(in.path("share-handles"), []byte("short"), 0o644)
	os.WriteFile(in.path("disk-reserve"), []byte("0"), 0o644)
	os.WriteFile(in.path("text-cache-mb"), []byte("512"), 0o644)
	if o := autoStartOptions(in); o.driver != "vfs" || o.share != share || o.shareHandles != "short" || o.diskReserve != "0" || o.textCache != "512" {
		t.Fatalf("driver %q share %q handles %q reserve %q text cache %q, want vfs, %s, short, 0 and 512", o.driver, o.share, o.shareHandles, o.diskReserve, o.textCache, share)
	}
	os.WriteFile(in.path("share"), []byte(filepath.Join(share, "gone")), 0o644)
	if o := autoStartOptions(in); o.share != "" {
		t.Fatalf("share %q of a missing folder was kept", o.share)
	}
}
