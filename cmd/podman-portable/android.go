package main

import (
	"bufio"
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
	// androidDataVolume holds Android's /data, so it survives upgrades and image-pin changes; `android reset` deletes it.
	androidDataVolume = "android-data"
	// androidPublish is the one place that says where adb is published on the host.
	androidPublish = "127.0.0.1:5555:5555"
	adbAddr        = "127.0.0.1:5555"
)

var androidBootArgs = []string{"androidboot.redroid_gpu_mode=guest", "androidboot.use_memfd=true"}

// androidRunArgs are the arguments of `podman run` for the container; androidExtraRunArgs is the per-OS hook.
func androidRunArgs() []string {
	a := []string{"run", "-d", "--name", androidContainer, "--privileged", "--restart", "unless-stopped", "-p", androidPublish, "-v", androidDataVolume + ":/data"}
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
	case "start", "stop", "status", "logs", "reset":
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
		fmt.Fprintf(os.Stderr, "usage: podman-portable android start|stop|status|logs|reset [options]\n\n")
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
			case "reset":
				rc, err = cmdAndroidReset(home, in, o)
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

// needsRecreate says whether the container was made from another image than this version pins ("" is unknown: no). The
// digest decides: podman reports a name@digest reference without its tag (docker.io/redroid/redroid@sha256:...).
func needsRecreate(have string) bool {
	return have != "" && !strings.HasSuffix(have, androidImage[strings.LastIndex(androidImage, "@"):])
}

// recreate replaces the container by one from the pinned image. Android's data is in the volume android-data, which is kept.
func (c *androidClient) recreate(have string) error {
	fmt.Printf("podman-portable: the android container runs %s; recreating it from %s (Android's data in volume %s is kept)\n",
		have, androidImage, androidDataVolume)
	if err := c.run("rm", "-f", "--ignore", androidContainer); err != nil {
		return fmt.Errorf("could not remove the android container: %v", err)
	}
	return c.pullAndRun()
}

func (c *androidClient) pullAndRun() error {
	fmt.Printf("podman-portable: pulling %s\n", androidImage)
	if err := c.run("pull", androidImage); err != nil {
		return fmt.Errorf("pull of the android image failed: %v", err)
	}
	if err := c.run(androidRunArgs()...); err != nil {
		return fmt.Errorf("could not run the android container: %v", err)
	}
	return nil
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
	state := c.containerState()
	if have := c.containerImage(); state != "absent" && needsRecreate(have) {
		if err := c.recreate(have); err != nil {
			return 1, err
		}
	} else {
		switch state {
		case "running":
		case "absent":
			if err := c.pullAndRun(); err != nil {
				return 1, err
			}
		default:
			if err := c.run("start", androidContainer); err != nil {
				return 1, fmt.Errorf("could not start the android container: %v", err)
			}
		}
	}
	return cmdAndroidStatus(home, in)
}

// yes says whether a confirmation answer is y or yes (any case).
func yes(answer string) bool {
	a := strings.ToLower(strings.TrimSpace(answer))
	return a == "y" || a == "yes"
}

// cmdAndroidReset deletes the container and the data volume; it asks first unless --yes, and refuses without a terminal.
func cmdAndroidReset(home string, in *instance, o *options) (int, error) {
	if !o.yes {
		if st, err := os.Stdin.Stat(); err != nil || st.Mode()&os.ModeCharDevice == 0 {
			return 1, errors.New("android reset needs --yes when not run in a terminal")
		}
		fmt.Printf("This deletes Android's data (container %s and volume %s). Continue? [y/N] ", androidContainer, androidDataVolume)
		line, _ := bufio.NewReader(os.Stdin).ReadString('\n')
		if !yes(line) {
			fmt.Println("podman-portable: android reset: cancelled")
			return 1, nil
		}
	}
	if in.running() == nil {
		if rc, err := cmdStart(home, in, o); err != nil || rc != 0 {
			return rc, err
		}
	}
	s := in.running()
	if s == nil {
		return 1, fmt.Errorf("the android engine did not stay up; see %s", in.path("logs"))
	}
	c, err := newAndroidClient(s)
	if err != nil {
		return 1, err
	}
	if err := c.run("rm", "-f", "--ignore", androidContainer); err != nil {
		return 1, fmt.Errorf("could not remove the android container: %v", err)
	}
	if err := c.run("volume", "exists", androidDataVolume); err == nil {
		if err := c.run("volume", "rm", "-f", androidDataVolume); err != nil {
			return 1, fmt.Errorf("could not remove the volume %s: %v", androidDataVolume, err)
		}
	}
	fmt.Println("podman-portable: android reset: container and data removed; the next android start begins fresh")
	return 0, nil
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
