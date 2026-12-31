package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// The android instance runs Android (redroid) in its own engine (ADR 0025). The image is pinned by digest.
const (
	androidImage     = "docker.io/redroid/redroid:15.0.0_64only-250627@sha256:b51bde9cef80f7bd7581148192f2b2f4d41f23c6344cfe88eceeb8ddd67490ee"
	androidContainer = "android"
	// androidPublish is the one place that says where adb is published on the host.
	androidPublish = "127.0.0.1:5555:5555"
	adbAddr        = "127.0.0.1:5555"
)

var androidBootArgs = []string{"androidboot.redroid_gpu_mode=guest", "androidboot.use_memfd=true"}

// androidRunArgs are the arguments of `podman run` for the container; androidExtraRunArgs is the per-OS hook.
func androidRunArgs() []string {
	a := []string{"run", "-d", "--name", androidContainer, "--privileged", "--restart", "unless-stopped", "-p", androidPublish}
	a = append(a, androidExtraRunArgs()...)
	a = append(a, androidImage)
	return append(a, androidBootArgs...)
}

var errUsage = errors.New("usage")

// parseAndroid parses the arguments after `android`: the subcommand, then the options of the usual flag set. errUsage means a
// missing or unknown subcommand or a bad flag (the flag package has printed that one already).
func parseAndroid(args []string) (string, *options, error) {
	if len(args) == 0 {
		return "", nil, errUsage
	}
	sub := args[0]
	switch sub {
	case "start", "stop", "status", "logs":
	default:
		return "", nil, errUsage
	}
	var o options
	if err := newFlagSet("android "+sub, &o).Parse(args[1:]); err != nil {
		return "", nil, errUsage
	}
	if err := checkOptions(&o); err != nil {
		return "", nil, err
	}
	if o.share != "" || o.shareHandles != "" {
		return "", nil, fmt.Errorf("--share and --share-handles are not available for android")
	}
	return sub, &o, nil
}

// runAndroid is `podman-portable android ...`; args are those after `android`.
func runAndroid(args []string) int {
	sub, o, err := parseAndroid(args)
	if errors.Is(err, errUsage) {
		fmt.Fprintf(os.Stderr, "usage: podman-portable android start|stop|status|logs [options]\n\n")
		fmt.Fprintf(os.Stderr, usage, version)
		return 2
	}
	var rc int
	if err == nil {
		var home string
		if home, err = homeDir(); err == nil {
			in := newInstance(home, instAndroid)
			switch sub {
			case "start":
				rc, err = cmdAndroidStart(home, in, o)
			case "stop":
				rc, err = cmdStop(home, in)
			case "status":
				rc, err = cmdAndroidStatus(home, in)
			case "logs":
				rc, err = cmdLogs(home, in, o)
			}
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "podman-portable:", err)
		return 1
	}
	return rc
}

// androidClient runs the engine's own podman client (the version that started the engine) against the instance.
type androidClient struct {
	path string
	env  []string
}

func newAndroidClient(s *engineState) (*androidClient, error) {
	payload := filepath.Dir(s.Runsc)
	path, err := clientPath(payload)
	if err != nil {
		return nil, err
	}
	return &androidClient{path, clientEnv(os.Environ(), payload, s)}, nil
}

// run runs podman with this process's output, so a pull shows its progress.
func (c *androidClient) run(args ...string) error {
	cmd := exec.Command(c.path, args...)
	cmd.Stdout, cmd.Stderr, cmd.Env = os.Stdout, os.Stderr, c.env
	return cmd.Run()
}

// out returns the trimmed stdout of podman, bounded by timeout.
func (c *androidClient) out(timeout time.Duration, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, c.path, args...)
	cmd.Env = c.env
	b, err := cmd.Output()
	return strings.TrimSpace(string(b)), err
}

// containerState is podman's state word of the android container, "absent" when there is none.
func (c *androidClient) containerState() string {
	st, err := c.out(30*time.Second, "container", "inspect", "--format", "{{.State.Status}}", androidContainer)
	if err != nil || st == "" {
		return "absent"
	}
	return st
}

// containerImage is the image name the android container was created from ("" when unknown).
func (c *androidClient) containerImage() string {
	img, _ := c.out(30*time.Second, "container", "inspect", "--format", "{{.ImageName}}", androidContainer)
	return img
}

// pinNote says what to do when the container was made from another image than this version pins. The container is never
// recreated by the launcher: Android's data lives in its writable layer and would be lost.
func pinNote(have string) string {
	if have == "" || have == androidImage {
		return ""
	}
	return fmt.Sprintf("podman-portable: note: the android container runs %s; this version pins %s.\n"+
		"  It keeps running the old image so Android's data stays. To move to the new image (this deletes Android's data):\n"+
		"  podman --url <socket of android status> rm -f %s, then podman-portable android start", have, androidImage, androidContainer)
}

// bootCompleted says whether Android reports sys.boot_completed=1; any failure is "no".
func (c *androidClient) bootCompleted() bool {
	v, err := c.out(10*time.Second, "exec", androidContainer, "/system/bin/getprop", "sys.boot_completed")
	return err == nil && v == "1"
}

// cmdAndroidStart starts (or attaches to, or upgrades) the android engine, then makes sure the container runs. It does not wait
// for Android's boot. The engine start releases the user lock before the pull, which has no time bound.
func cmdAndroidStart(home string, in *instance, o *options) (int, error) {
	if rc, err := cmdStart(home, in, o); err != nil || rc != 0 {
		return rc, err
	}
	s := in.running()
	if s == nil {
		return 1, fmt.Errorf("the android engine did not stay up; see %s", in.path("logs"))
	}
	c, err := newAndroidClient(s)
	if err != nil {
		return 1, err
	}
	switch c.containerState() {
	case "running":
		if n := pinNote(c.containerImage()); n != "" {
			fmt.Println(n)
		}
	case "absent":
		fmt.Printf("podman-portable: pulling %s\n", androidImage)
		if err := c.run("pull", androidImage); err != nil {
			return 1, fmt.Errorf("pull of the android image failed: %v", err)
		}
		if err := c.run(androidRunArgs()...); err != nil {
			return 1, fmt.Errorf("could not run the android container: %v", err)
		}
	default:
		if n := pinNote(c.containerImage()); n != "" {
			fmt.Println(n)
		}
		if err := c.run("start", androidContainer); err != nil {
			return 1, fmt.Errorf("could not start the android container: %v", err)
		}
	}
	return cmdAndroidStatus(home, in)
}

// cmdAndroidStatus is the status of the instance plus its container and adb lines.
func cmdAndroidStatus(home string, in *instance) (int, error) {
	if rc, err := cmdStatus(home, in); rc != 0 || err != nil {
		return rc, err
	}
	c, err := newAndroidClient(in.running())
	if err != nil {
		return 1, err
	}
	boot := "no"
	if c.bootCompleted() {
		boot = "yes"
	}
	fmt.Printf("  android: container %s %s, boot completed: %s\n", androidContainer, c.containerState(), boot)
	fmt.Printf("  adb:     adb connect %s\n", adbAddr)
	return 0, nil
}
