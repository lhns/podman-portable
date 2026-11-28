// Command podman-portable runs unmodified Podman on Windows as a standard user, inside runsc.exe (gVisor for Windows),
// from one executable that carries runsc.exe and the engine image. Unofficial: not affiliated with Podman, Red Hat or Google.
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"time"
)

const usage = `podman-portable %s: Podman on Windows without admin rights, Hyper-V, WSL or a VM (unofficial)

  podman-portable start     [options]   start the engine (first run unpacks about 1 GB) and wait until it answers
  podman-portable stop      [options]   stop the engine gracefully (SIGTERM, then wait)
  podman-portable status    [options]   show the engine and how to connect to it
  podman-portable logs      [options]   show the engine's logs (-n lines, -f follow)
  podman-portable uninstall [options]   stop nothing, refuse if an engine runs; remove the unpacked files (--purge-data: images too)

options:
  --name NAME            instance (default "default"): its own sandbox, data folder, pipe \.\pipe\podman-NAME and socket
  --data DIR             data folder of the instance (default %%LOCALAPPDATA%%\podman-portable\instances\NAME)
  --share DIR            Windows folder containers may bind-mount from (appears as /mnt/<drive>/<path>)
  --storage-driver D     overlay (default) or vfs; a data folder keeps the driver it was made with
  --pipe NAME            pipe name (default podman-NAME)
  --timeout SECONDS      how long start waits for the engine (default 300)
`

var nameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$`)

type options struct {
	name, data, share, driver, pipe string
	timeout                         int
	lines                           int
	follow, purge, all              bool
}

func (o *options) flags(cmd string) *flag.FlagSet {
	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	fs.StringVar(&o.name, "name", "default", "instance name")
	fs.StringVar(&o.data, "data", "", "data folder")
	fs.StringVar(&o.share, "share", "", "shared folder")
	fs.StringVar(&o.driver, "storage-driver", "overlay", "overlay or vfs")
	fs.StringVar(&o.pipe, "pipe", "", "pipe name")
	fs.IntVar(&o.timeout, "timeout", 300, "seconds")
	fs.IntVar(&o.lines, "n", 50, "log lines")
	fs.BoolVar(&o.follow, "f", false, "follow the logs")
	fs.BoolVar(&o.purge, "purge-data", false, "uninstall: delete the data folders too")
	fs.BoolVar(&o.all, "all", false, "status: all instances")
	return fs
}

func main() {
	if len(os.Args) < 2 || os.Args[1] == "help" || os.Args[1] == "-h" || os.Args[1] == "--help" {
		fmt.Printf(usage, version)
		return
	}
	cmd := os.Args[1]
	if cmd == "version" {
		fmt.Println(version)
		return
	}
	var o options
	fs := o.flags(cmd)
	if err := fs.Parse(os.Args[2:]); err != nil {
		os.Exit(2)
	}
	if !nameRe.MatchString(o.name) {
		fatal(fmt.Errorf("invalid --name %q (letters, digits, - and _)", o.name))
	}
	if o.driver != "overlay" && o.driver != "vfs" {
		fatal(fmt.Errorf("--storage-driver must be overlay or vfs"))
	}
	home, err := homeDir()
	if err != nil {
		fatal(err)
	}
	var rc int
	switch cmd {
	case "start":
		rc, err = cmdStart(home, &o)
	case "stop":
		rc, err = cmdStop(home, &o)
	case "status":
		rc, err = cmdStatus(home, &o)
	case "logs":
		rc, err = cmdLogs(home, &o)
	case "uninstall":
		rc, err = cmdUninstall(home, &o)
	default:
		fmt.Fprintf(os.Stderr, "unknown command %q\n\n", cmd)
		fmt.Fprintf(os.Stderr, usage, version)
		os.Exit(2)
	}
	if err != nil {
		fatal(err)
	}
	os.Exit(rc)
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "podman-portable:", err)
	os.Exit(1)
}

// instance is one engine: one sandbox with many containers. Instances run side by side, each with its own data folder.
type instance struct {
	name, id, pipe, data, sock string
}

func newInstance(home string, o *options) (*instance, error) {
	i := &instance{name: o.name, id: "podman-portable-" + o.name, pipe: o.pipe, data: o.data}
	if i.pipe == "" {
		i.pipe = "podman-" + o.name
	}
	if i.data == "" {
		i.data = filepath.Join(home, "instances", o.name)
	}
	abs, err := filepath.Abs(i.data)
	if err != nil {
		return nil, err
	}
	i.data = abs
	i.sock = filepath.Join(i.data, "sock", "podman.sock")
	return i, nil
}

func (i *instance) path(parts ...string) string { return filepath.Join(append([]string{i.data}, parts...)...) }

func secs(n int) time.Duration { return time.Duration(n) * time.Second }
