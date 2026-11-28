// Command podman-portable runs unmodified Podman on Windows as a standard user, inside runsc.exe (gVisor for Windows),
// from one executable that carries runsc.exe and the engine image. Unofficial: not affiliated with Podman, Red Hat or Google.
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

const usage = `podman-portable %s: Podman on Windows without admin rights, Hyper-V, WSL or a VM (unofficial)

One engine per Windows user: all your containers run in one sandbox that behaves like Linux Podman.

  podman-portable start     [options]   start the engine (first run unpacks about 1 GB) and wait until it answers;
                                        if it already runs, say so and show how to connect
  podman-portable stop                  stop the engine gracefully (SIGTERM, then wait)
  podman-portable status                show the engine and how to connect to it
  podman-portable logs      [-n N] [-f] show the engine's logs
  podman-portable uninstall [--purge-data]   remove the unpacked files; refuses while the engine runs

start options:
  --share DIR            Windows folder containers may bind-mount from (appears as /mnt/<drive>/<path>)
  --storage-driver D     overlay (default) or vfs; the data folder keeps the driver it was made with
  --timeout SECONDS      how long start waits for the engine (default 300)
`

// The one engine of a user. The name derives the pipe, the data folder, the sandbox id and the connection name;
// a --name flag could come back later without changing any of them.
const instanceName = "default"

type options struct {
	share, driver  string
	timeout, lines int
	follow, purge  bool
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
	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	fs.StringVar(&o.share, "share", "", "shared folder")
	fs.StringVar(&o.driver, "storage-driver", "overlay", "overlay or vfs")
	fs.IntVar(&o.timeout, "timeout", 300, "seconds")
	fs.IntVar(&o.lines, "n", 50, "log lines")
	fs.BoolVar(&o.follow, "f", false, "follow the logs")
	fs.BoolVar(&o.purge, "purge-data", false, "uninstall: delete the data folder too")
	if err := fs.Parse(os.Args[2:]); err != nil {
		os.Exit(2)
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
		rc, err = cmdStop(home)
	case "status":
		rc, err = cmdStatus(home)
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

// instance is the engine: one sandbox with all the user's containers.
type instance struct {
	name, id, pipe, data, sock string
}

func newInstance(home string) *instance {
	i := &instance{name: instanceName, id: "podman-portable-" + instanceName, pipe: "podman-" + instanceName}
	i.data = filepath.Join(home, "instances", instanceName)
	i.sock = filepath.Join(i.data, "sock", "podman.sock")
	return i
}

func (i *instance) path(parts ...string) string {
	return filepath.Join(append([]string{i.data}, parts...)...)
}

func secs(n int) time.Duration { return time.Duration(n) * time.Second }
