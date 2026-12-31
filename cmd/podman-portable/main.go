// Command podman-portable runs unmodified Podman as a standard user inside runsc (gVisor; runsc.exe on Windows, a rootless
// runsc on Linux), from one executable that carries runsc and the engine image. Unofficial: not affiliated with Podman, Red Hat or Google.
package main

import (
	"flag"
	"fmt"
	"os"
	"os/user"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// checkShareHandles checks --share-handles: short or parked, on Windows only (a Linux share is a plain bind mount, which
// keeps no handle; ADR 0014).
func checkShareHandles(h string) error {
	switch {
	case h == "":
		return nil
	case runtime.GOOS != "windows":
		return fmt.Errorf("--share-handles is for Windows only")
	case h != "short" && h != "parked":
		return fmt.Errorf("--share-handles must be short or parked")
	}
	return nil
}

// defaultReserveMiB is the --disk-reserve default (gvisor-windows ADR 0044).
const defaultReserveMiB = 256

// checkDiskReserve checks --disk-reserve: "" (the default) or a non-negative number of MiB; 0 is off.
func checkDiskReserve(s string) error {
	if s == "" {
		return nil
	}
	if n, err := strconv.ParseUint(s, 10, 32); err != nil || strconv.FormatUint(n, 10) != s {
		return fmt.Errorf("--disk-reserve must be a non-negative number of MiB (0 = off)")
	}
	return nil
}

// checkTextCache checks --text-cache-mb: "" (adaptive, gvisor-windows ADR 0066) or an integer of MB from 64 to 8192, on
// Windows only (the cache is the Windows engine's).
func checkTextCache(s string) error {
	if s == "" {
		return nil
	}
	if runtime.GOOS != "windows" {
		return fmt.Errorf("--text-cache-mb is for Windows only")
	}
	if n, err := strconv.ParseUint(s, 10, 32); err != nil || strconv.FormatUint(n, 10) != s || n < 64 || n > 8192 {
		return fmt.Errorf("--text-cache-mb must be a number of MB from 64 to 8192")
	}
	return nil
}

// reserveBytes is the reserve of a --disk-reserve value in bytes ("" is the default); it assumes checkDiskReserve passed.
func reserveBytes(s string) int64 {
	if s == "" {
		return defaultReserveMiB << 20
	}
	n, _ := strconv.ParseInt(s, 10, 64)
	return n << 20
}

type options struct {
	share, driver string
	// shareHandles is --share-handles: short (default, also "") or parked (ADR 0014, gvisor-windows ADR 0036).
	shareHandles string
	// diskReserve is --disk-reserve in MiB; "" is the default (defaultReserveMiB).
	diskReserve string
	// textCache is --text-cache-mb: "" leaves the engine's patched-code cache adaptive (gvisor-windows ADR 0066).
	textCache      string
	timeout, lines int
	follow, purge  bool
	force          bool
	// yes is android reset --yes.
	yes bool
	// Set only by an upgrade that starts the engine from a recorded state (see upgrade.go).
	payloadDir, stateVersion, natDNS string
	spec                             []byte
	flags                            []string
}

func main() {
	if t := clientTool(); t != "" {
		os.Exit(runClient(t, os.Args[1:]))
	}
	if len(os.Args) < 2 || os.Args[1] == "help" || os.Args[1] == "-h" || os.Args[1] == "--help" {
		fmt.Printf(usage, version)
		return
	}
	cmd := os.Args[1]
	if cmd == "version" || cmd == "--version" {
		fmt.Println(version)
		return
	}
	if rc, ok := hiddenCommand(cmd, os.Args[2:]); ok {
		os.Exit(rc)
	}
	if cmd == "podman" || cmd == "docker" {
		os.Exit(runClient(cmd, os.Args[2:]))
	}
	if cmd == "android" {
		os.Exit(runAndroid(os.Args[2:]))
	}
	var o options
	fs := newFlagSet(cmd, &o)
	if err := fs.Parse(os.Args[2:]); err != nil {
		os.Exit(2)
	}
	if err := checkOptions(&o); err != nil {
		fatal(err)
	}
	home, err := homeDir()
	if err != nil {
		fatal(err)
	}
	def := newInstance(home, instDefault)
	var rc int
	switch cmd {
	case "start":
		rc, err = cmdStart(home, def, &o)
	case "stop":
		rc, err = cmdStop(home, def)
	case "status":
		rc, err = cmdStatusAll(home)
	case "logs":
		rc, err = cmdLogs(home, def, &o)
	case "install":
		rc, err = cmdInstall(home, &o)
	case "uninstall":
		rc, err = cmdUninstall(home, &o)
	case "upgrade":
		rc, err = cmdUpgrade(home, &o)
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

// newFlagSet is the flag set of every command that takes options; android shares it.
func newFlagSet(cmd string, o *options) *flag.FlagSet {
	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	fs.StringVar(&o.share, "share", "", "shared folder")
	fs.StringVar(&o.shareHandles, "share-handles", "", "short or parked (Windows)")
	fs.StringVar(&o.diskReserve, "disk-reserve", "", "MiB kept free for the engine (default 256, 0 = off)")
	fs.StringVar(&o.textCache, "text-cache-mb", "", "MB of patched-code cache, 64..8192 (default adaptive, Windows)")
	fs.StringVar(&o.driver, "storage-driver", "overlay", "overlay or vfs")
	fs.IntVar(&o.timeout, "timeout", 300, "seconds")
	fs.IntVar(&o.lines, "n", 50, "log lines")
	fs.BoolVar(&o.follow, "f", false, "follow the logs")
	fs.BoolVar(&o.force, "force", false, "install: replace podman and docker in the folder even if they are not ours")
	fs.BoolVar(&o.purge, "purge-data", false, "uninstall: delete the data folder too")
	fs.BoolVar(&o.yes, "yes", false, "android reset: no confirmation")
	return fs
}

// checkOptions validates the parsed options.
func checkOptions(o *options) error {
	if o.driver != "overlay" && o.driver != "vfs" {
		return fmt.Errorf("--storage-driver must be overlay or vfs")
	}
	if err := checkShareHandles(o.shareHandles); err != nil {
		return err
	}
	if err := checkDiskReserve(o.diskReserve); err != nil {
		return err
	}
	return checkTextCache(o.textCache)
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "podman-portable:", err)
	os.Exit(1)
}

// instance is an engine: one sandbox with all the containers of its name (default: the user's; android: Android's).
type instance struct {
	name, id, pipe, data, sock string
	// extraFlags and extraDevices come from instanceTable.
	extraFlags   []string
	extraDevices []m
}

func newInstance(home, name string) *instance {
	i := &instance{name: name, id: "podman-portable-" + name, pipe: pipeName(name)}
	i.data = filepath.Join(home, "instances", name)
	i.sock = filepath.Join(i.data, "sock", "podman.sock")
	x := instanceTable[name]
	i.extraFlags, i.extraDevices = x.flags, x.devices
	return i
}

// pipeName is the named pipe of the engine. Pipe names are one machine-wide namespace, so the Windows user is part of it:
// two users on one machine each get their own engine and pipe. Characters a pipe name cannot hold become "_".
func pipeName(instance string) string {
	n := "user"
	if u, err := user.Current(); err == nil && u.Username != "" {
		n = u.Username
	}
	n = n[strings.LastIndexAny(n, `\/`)+1:]
	n = strings.Map(func(r rune) rune {
		if r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '.' || r == '-' {
			return r
		}
		return '_'
	}, n)
	return "podman-" + n + "-" + instance
}

func (i *instance) path(parts ...string) string {
	return filepath.Join(append([]string{i.data}, parts...)...)
}

func secs(n int) time.Duration { return time.Duration(n) * time.Second }
