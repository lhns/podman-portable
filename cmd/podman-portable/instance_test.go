package main

import (
	"fmt"
	"path/filepath"
	"strings"
	"testing"
)

func TestNewInstanceByName(t *testing.T) {
	home := t.TempDir()
	a := newInstance(home, instAndroid)
	if a.name != "android" || a.id != "podman-portable-android" || a.data != filepath.Join(home, "instances", "android") ||
		a.sock != filepath.Join(home, "instances", "android", "sock", "podman.sock") || !strings.HasSuffix(a.pipe, "-android") {
		t.Errorf("android instance: %+v", a)
	}
	d := newInstance(home, instDefault)
	if d.id != "podman-portable-default" || d.data != filepath.Join(home, "instances", "default") || !strings.HasSuffix(d.pipe, "-default") {
		t.Errorf("default instance: %+v", d)
	}
	if d.extraFlags != nil || d.extraDevices != nil {
		t.Errorf("the default instance has extras: %v %v", d.extraFlags, d.extraDevices)
	}
	if strings.Join(a.extraFlags, " ") != "--binder --ebpf --kernel-release=6.6.0" {
		t.Errorf("android flags %v", a.extraFlags)
	}
}

func TestAndroidDevices(t *testing.T) {
	d := newInstance(t.TempDir(), instAndroid).extraDevices
	if len(d) != 65 {
		t.Fatalf("%d devices, want mapper/control and 64 loops", len(d))
	}
	if d[0]["path"] != "/dev/mapper/control" || d[0]["type"] != "c" || d[0]["major"] != 10 || d[0]["minor"] != 236 {
		t.Errorf("control: %v", d[0])
	}
	for n := 0; n < 64; n++ {
		l := d[n+1]
		if l["path"] != fmt.Sprintf("/dev/loop%d", n) {
			t.Errorf("loop %d: %v", n, l)
		}
		if l["type"] != "b" || l["major"] != 7 || l["minor"] != n || l["fileMode"] != 0o660 || l["uid"] != 0 || l["gid"] != 0 {
			t.Errorf("loop %d: %v", n, l)
		}
	}
}

// devicesOf is the device list of an engine spec (the same shape on both OSes).
func devicesOf(spec m) []m { return spec["linux"].(m)["devices"].([]m) }

func TestParseAndroid(t *testing.T) {
	for _, sub := range []string{"start", "stop", "status", "logs"} {
		if got, _, err := parseAndroid([]string{sub}); err != nil || got != sub {
			t.Errorf("%s: %q %v", sub, got, err)
		}
	}
	_, o, err := parseAndroid([]string{"start", "--timeout", "7", "--storage-driver", "vfs", "--disk-reserve", "0"})
	if err != nil || o.timeout != 7 || o.driver != "vfs" || o.diskReserve != "0" {
		t.Errorf("start options: %+v %v", o, err)
	}
	if _, o, err := parseAndroid([]string{"logs", "-n", "5", "-f"}); err != nil || o.lines != 5 || !o.follow {
		t.Errorf("logs options: %+v %v", o, err)
	}
	for _, args := range [][]string{{"start", "--share", "/x"}, {"start", "--share-handles", "short"}} {
		if _, _, err := parseAndroid(args); err == nil || err == errUsage {
			t.Errorf("%v: want a refusal, got %v", args, err)
		}
	}
	for _, args := range [][]string{nil, {"bogus"}, {"--timeout", "5"}, {"start", "--nope"}} {
		if _, _, err := parseAndroid(args); err != errUsage {
			t.Errorf("%v: want usage, got %v", args, err)
		}
	}
}

// The env of a client call points CONTAINER_HOST and DOCKER_HOST at the instance's engine and drops a stale connection name.
func TestClientEnv(t *testing.T) {
	s := &engineState{Sock: filepath.Join(t.TempDir(), "podman.sock"), Pipe: "podman-u-android"}
	env := clientEnv([]string{"A=1", "CONTAINER_HOST=old", "CONTAINER_CONNECTION=x"}, "/p", s)
	podman, docker := clientEndpoints(s)
	got := map[string]string{}
	for _, kv := range env {
		k, v, _ := strings.Cut(kv, "=")
		got[k] = v
	}
	if got["CONTAINER_HOST"] != podman || got["DOCKER_HOST"] != docker || got["A"] != "1" {
		t.Errorf("env %v", env)
	}
	if _, ok := got["CONTAINER_CONNECTION"]; ok {
		t.Errorf("CONTAINER_CONNECTION kept: %v", env)
	}
	if strings.Count(strings.Join(env, "\n"), "CONTAINER_HOST=") != 1 {
		t.Errorf("CONTAINER_HOST twice: %v", env)
	}
}

func TestAndroidRunArgs(t *testing.T) {
	a := strings.Join(androidRunArgs(), " ")
	want := "run -d --name android --privileged --restart unless-stopped -p 127.0.0.1:5555:5555 -v android-data:/data " + androidImage + " androidboot.redroid_gpu_mode=guest androidboot.use_memfd=true"
	if !strings.Contains(a, "@sha256:") || a != want {
		t.Errorf("run args %q", a)
	}
}

func TestNeedsRecreate(t *testing.T) {
	if needsRecreate("") || needsRecreate(androidImage) {
		t.Error("recreate for the pinned image or an unknown one")
	}
	// podman's ImageName of a container run from the pin drops the tag (CI run 53011440987)
	if needsRecreate("docker.io/redroid/redroid@sha256:b51bde9cef80f7bd7581148192f2b2f4d41f23c6344cfe88eceeb8ddd67490ee") {
		t.Error("recreate for the pin reported without its tag")
	}
	for _, other := range []string{"docker.io/redroid/redroid:old", "docker.io/redroid/redroid:15.0.0_64only-250627", "docker.io/redroid/redroid@sha256:0000"} {
		if !needsRecreate(other) {
			t.Errorf("no recreate for %s", other)
		}
	}
}

func TestAndroidReset(t *testing.T) {
	for _, c := range []struct {
		args []string
		yes  bool
	}{{[]string{"reset"}, false}, {[]string{"reset", "--yes"}, true}} {
		sub, o, err := parseAndroid(c.args)
		if err != nil || sub != "reset" || o.yes != c.yes {
			t.Errorf("%v: %q %v %v", c.args, sub, o, err)
		}
	}
	for a, want := range map[string]bool{"y\n": true, "YES\n": true, "Y": true, "": false, "\n": false, "n\n": false, "maybe": false} {
		if yes(a) != want {
			t.Errorf("yes(%q) = %v", a, !want)
		}
	}
}

func TestAndroidRunArgsData(t *testing.T) {
	if !strings.Contains(strings.Join(androidRunArgs(), " "), "-v android-data:/data") {
		t.Error("no data volume")
	}
}
