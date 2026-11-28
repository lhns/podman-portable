package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// The engine on Linux is two things: runsc (the rootless sandbox with Podman in it) and a supervisor, this launcher
// re-executed as the hidden command __serve. The supervisor owns engine.lock for the engine's life, starts runsc, serves the
// unix socket for the podman client and the Docker CLI (each connection is relayed into the sandbox by `runsc exec` running
// `podman system dial-stdio`, so the API is on no TCP port and only this user can reach it), and cleans
// up when runsc ends. start spawns it detached; stop signals it.

func printConnect(i *instance, s *engineState) {
	fmt.Printf("  podman:  podman system connection add --default %s unix://%s\n", i.id, s.Sock)
	fmt.Printf("  docker:  DOCKER_HOST=unix://%s\n", s.Sock)
	fmt.Printf("  data:    %s\n", i.data)
}

// socketPath is where the client socket goes: a folder only this user can enter, in $XDG_RUNTIME_DIR when there is one.
func socketPath(in *instance) string {
	if d := os.Getenv("XDG_RUNTIME_DIR"); d != "" && filepath.IsAbs(d) {
		if st, err := os.Stat(d); err == nil && st.IsDir() {
			return filepath.Join(d, "podman-portable", "podman.sock")
		}
	}
	return in.sock
}

// preflight checks that the kernel lets an unprivileged user make a user namespace, which rootless runsc needs. It reads the
// sysctls; it never changes them.
func preflight() error {
	if os.Getenv("PODMAN_PORTABLE_SKIP_PREFLIGHT") != "" {
		return nil
	}
	read := func(name string) string {
		b, err := os.ReadFile("/proc/sys/" + strings.ReplaceAll(name, ".", "/"))
		if err != nil {
			return ""
		}
		return strings.TrimSpace(string(b))
	}
	var fix, why string
	switch {
	case read("kernel.apparmor_restrict_unprivileged_userns") == "1":
		fix, why = "kernel.apparmor_restrict_unprivileged_userns=0", "AppArmor restricts unprivileged user namespaces (the default of Ubuntu 23.10 and later)"
	case read("kernel.unprivileged_userns_clone") == "0":
		fix, why = "kernel.unprivileged_userns_clone=1", "unprivileged user namespaces are disabled"
	case read("user.max_user_namespaces") == "0":
		fix, why = "user.max_user_namespaces=15000", "no user namespaces are allowed"
	default:
		return nil
	}
	return fmt.Errorf("the sandbox needs an unprivileged user namespace, and this kernel blocks it: %s.\n"+
		"An administrator can allow it (podman-portable never changes system settings):\n"+
		"    sudo sysctl -w %s\n"+
		"and, to keep it after a reboot, put \"%s\" in a file in /etc/sysctl.d/.\n"+
		"To skip this check, set PODMAN_PORTABLE_SKIP_PREFLIGHT=1", why, fix, fix)
}

func readNameservers(path string) []string {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var out []string
	for _, l := range strings.Split(string(b), "\n") {
		if f := strings.Fields(l); len(f) >= 2 && f[0] == "nameserver" && net.ParseIP(f[1]) != nil {
			out = append(out, f[1])
		}
	}
	return out
}

// pickNameserver chooses the upstream DNS server (ip:53) for runsc's NAT, which forwards the guest's queries to it. When the
// host's own list is only loopback (the systemd-resolved stub 127.0.0.53), the upstreams that resolved keeps are better.
func pickNameserver(host, upstream []string) string {
	loopback := func(s string) bool { return net.ParseIP(s).IsLoopback() }
	hostReal := false
	for _, s := range host {
		hostReal = hostReal || !loopback(s)
	}
	list := host
	if !hostReal && len(upstream) > 0 {
		list = upstream
	}
	var v4 []string
	for _, s := range list {
		if net.ParseIP(s).To4() != nil {
			v4 = append(v4, s)
		}
	}
	for _, c := range [][]string{v4, list} {
		for _, s := range c {
			if !loopback(s) {
				return net.JoinHostPort(s, "53")
			}
		}
		if len(c) > 0 {
			return net.JoinHostPort(c[0], "53")
		}
	}
	return ""
}

func natDNS() string {
	return pickNameserver(readNameservers("/etc/resolv.conf"), readNameservers("/run/systemd/resolve/resolv.conf"))
}

func cmdStart(home string, o *options) (int, error) {
	in := newInstance(home)
	if err := os.MkdirAll(in.data, 0o700); err != nil {
		return 1, err
	}
	// One engine per user: a flock serializes starts from any copy of the launcher; the supervisor holds engine.lock while
	// the engine lives, which is the real guard (a pid file alone can be stale).
	release, err := userLock(in.data, 15*time.Minute)
	if err != nil {
		return 1, err
	}
	defer release()
	if s := in.running(); s != nil {
		return startOrAttach(home, in, s, o)
	}
	return startEngine(home, in, o)
}

// userLockFor takes the per-user lock (the upgrade command holds it for the whole stop and start).
func userLockFor(in *instance) (func(), error) {
	if err := os.MkdirAll(in.data, 0o700); err != nil {
		return nil, err
	}
	return userLock(in.data, 15*time.Minute)
}

// startEngine starts the engine with the per-user lock held and no engine running. o.payloadDir, o.spec, o.flags and
// o.stateVersion are only set when an upgrade puts the old engine back; o.natDNS carries the old engine's upstream DNS.
func startEngine(home string, in *instance, o *options) (int, error) {
	var err error
	if lockHeld(in.path("engine.lock")) {
		return 1, fmt.Errorf("an engine supervisor of this user holds %s but records no engine; wait a moment, or end the process 'podman-portable __serve' and start again", in.path("engine.lock"))
	}
	if err := preflight(); err != nil {
		return 1, err
	}
	driverFile := in.path("driver")
	if b, err := os.ReadFile(driverFile); err == nil && strings.TrimSpace(string(b)) != o.driver {
		have := strings.TrimSpace(string(b))
		return 1, fmt.Errorf("the data folder %s was made with the %s driver; pass --storage-driver %s or delete the folder", in.data, have, have)
	}
	payload := o.payloadDir
	if payload == "" {
		if payload, err = ensurePayload(home); err != nil {
			return 1, err
		}
	}
	runsc := filepath.Join(payload, "runsc")
	storage, logs, bundle, state := in.path("storage"), in.path("logs"), in.path("bundle"), in.path("state")
	for _, d := range []string{storage, logs, bundle, state} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			return 1, err
		}
	}
	os.WriteFile(driverFile, []byte(o.driver), 0o644)
	share := ""
	if o.share != "" {
		if share, err = filepath.Abs(o.share); err != nil {
			return 1, err
		}
		if st, err := os.Stat(share); err != nil || !st.IsDir() {
			return 1, fmt.Errorf("--share %s is not a folder", share)
		}
	}
	spec := o.spec
	if spec == nil {
		if spec, err = json.MarshalIndent(engineSpec(in.id, filepath.Join(payload, "rootfs"), storage, share, o.driver), "", " "); err != nil {
			return 1, err
		}
	}
	if err := os.WriteFile(filepath.Join(bundle, "config.json"), spec, 0o644); err != nil {
		return 1, err
	}
	sock := socketPath(in)
	if len(sock) > 100 {
		return 1, fmt.Errorf("the socket path %s is too long for a unix socket; set XDG_RUNTIME_DIR or XDG_DATA_HOME to a shorter folder", sock)
	}
	dns := o.natDNS
	if dns == "" {
		dns = natDNS()
	}
	flags := runscFlags(state, dns)
	if o.flags != nil {
		flags = o.flags
	} else if e := os.Getenv("RUNSC_EXTRA_FLAGS"); e != "" {
		flags = append(flags, strings.Fields(e)...)
	}
	st := engineState{ID: in.id, Sock: sock, Driver: o.driver, Share: share, Runsc: runsc, Version: stateVersion(o), Flags: flags}
	cfg, _ := json.Marshal(st)
	cfgPath := in.path("serve.json")
	if err := os.WriteFile(cfgPath, cfg, 0o600); err != nil {
		return 1, err
	}
	os.Remove(in.path("engine.json"))
	stamp := time.Now().Format("20060102-150405")
	outF, err := os.Create(filepath.Join(logs, "engine-"+stamp+".out"))
	if err != nil {
		return 1, err
	}
	defer outF.Close()
	errF, err := os.Create(filepath.Join(logs, "engine-"+stamp+".err"))
	if err != nil {
		return 1, err
	}
	defer errF.Close()
	self, err := os.Executable()
	if err != nil {
		return 1, err
	}
	cmd := exec.Command(self, "__serve", cfgPath)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = nil, outF, errF
	cmd.Env = os.Environ()
	detach(cmd)
	if err := cmd.Start(); err != nil {
		return 1, err
	}
	fmt.Printf("podman-portable: %s: supervisor pid %d, socket %s\n", in.name, cmd.Process.Pid, sock)
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	deadline := time.Now().Add(secs(o.timeout))
	for time.Now().Before(deadline) {
		select {
		case err := <-exited:
			return 1, fmt.Errorf("the engine supervisor exited (%v); see %s", err, logs)
		case <-time.After(3 * time.Second):
		}
		if ping(sock) {
			if s := in.loadState(); s != nil {
				fmt.Println("podman-portable: engine answers")
				printConnect(in, s)
				removeOldVersions(home)
				return 0, nil
			}
		}
	}
	if s := in.loadState(); s != nil {
		terminate(in, s)
	} else {
		cmd.Process.Signal(syscall.SIGTERM)
	}
	return 1, fmt.Errorf("the engine did not answer within %d s; see %s", o.timeout, logs)
}

// terminate ends the engine: SIGTERM to the supervisor, which asks Podman to exit (runsc kill TERM) and waits for it; after
// that, a hard kill of the sandbox through runsc, which reaches the sentry and gofer that a signal to one pid would not.
func terminate(in *instance, s *engineState) {
	syscall.Kill(s.PID, syscall.SIGTERM)
	if waitExit(s.PID, 90*time.Second) {
		return
	}
	fmt.Println("podman-portable: no exit 90 s after SIGTERM, killing")
	hardKill(s)
	syscall.Kill(s.PID, syscall.SIGKILL)
	waitExit(s.PID, 30*time.Second)
	os.Remove(in.path("engine.json"))
	os.Remove(s.Sock)
}

func runscCmd(s *engineState, args ...string) *exec.Cmd {
	return exec.Command(s.Runsc, append(append([]string{}, s.Flags...), args...)...)
}

func hardKill(s *engineState) {
	runscCmd(s, "kill", s.ID, "KILL").Run()
	time.Sleep(2 * time.Second)
	runscCmd(s, "delete", "--force", s.ID).Run()
}

// stopEngine ends the engine with the runsc and flags recorded in its state (whatever version this launcher is).
func stopEngine(in *instance, s *engineState) { terminate(in, s) }

func cmdStop(home string) (int, error) {
	in := newInstance(home)
	s := in.running()
	if s == nil {
		fmt.Printf("podman-portable: %s not running\n", in.name)
		os.Remove(in.path("engine.json"))
		return 0, nil
	}
	stopEngine(in, s)
	fmt.Printf("podman-portable: %s stopped\n", in.name)
	return 0, nil
}

func cmdStatus(home string) (int, error) {
	in := newInstance(home)
	s := in.running()
	if s == nil {
		fmt.Println("podman-portable: the engine is not running")
		return 1, nil
	}
	fmt.Printf("podman-portable: running (supervisor pid %d, version %s), socket %s\n", s.PID, s.Version, s.Sock)
	if s.Version != version {
		fmt.Printf("  note: this launcher is version %s; to upgrade: podman-portable upgrade\n", version)
	}
	printConnect(in, s)
	return 0, nil
}

func cmdUninstall(home string, o *options) (int, error) {
	if newInstance(home).running() != nil {
		return 1, fmt.Errorf("the engine is running; stop it first (podman-portable stop)")
	}
	removeInstalled(home)
	es, _ := os.ReadDir(home)
	for _, e := range es {
		if e.Name() == "bin" {
			os.Remove(filepath.Join(home, "bin"))
			continue
		}
		if e.Name() == "instances" || e.Name() == "unpack.lock" {
			continue
		}
		fmt.Println("removing", filepath.Join(home, e.Name()))
		if err := removeAll(filepath.Join(home, e.Name())); err != nil {
			return 1, err
		}
	}
	if o.purge {
		fmt.Println("removing", filepath.Join(home, "instances"))
		if err := removeAll(filepath.Join(home, "instances")); err != nil {
			return 1, err
		}
		os.RemoveAll(home)
	} else {
		fmt.Println("kept the data folder (images, containers, volumes) in", filepath.Join(home, "instances"), "; --purge-data deletes it")
	}
	fmt.Println("delete the podman-portable binary yourself; it cannot remove what it runs from")
	return 0, nil
}

func hiddenCommand(cmd string, args []string) (int, bool) {
	if cmd != "__serve" || len(args) != 1 {
		return 0, false
	}
	return serve(args[0]), true
}

// serve is the supervisor (see the top of this file). cfgPath is the serve.json that start wrote beside engine.json.
func serve(cfgPath string) int {
	logf := func(f string, a ...any) { fmt.Fprintf(os.Stderr, "podman-portable supervisor: "+f+"\n", a...) }
	raw, err := os.ReadFile(cfgPath)
	if err != nil {
		logf("%v", err)
		return 1
	}
	var s engineState
	if err := json.Unmarshal(raw, &s); err != nil {
		logf("%v", err)
		return 1
	}
	data := filepath.Dir(cfgPath)
	unlock, err := lockFile(filepath.Join(data, "engine.lock"), 0)
	if err != nil {
		logf("another engine of this user is running: %v", err)
		return 3
	}
	defer unlock()
	s.PID = os.Getpid()
	sj, _ := json.Marshal(s)
	if err := os.WriteFile(filepath.Join(data, "engine.json"), sj, 0o644); err != nil {
		logf("%v", err)
		return 1
	}
	defer os.Remove(filepath.Join(data, "engine.json"))
	// Leftovers of a sandbox that was killed hard would make `run` fail on the same id.
	runscCmd(&s, "delete", "--force", s.ID).Run()

	if err := os.MkdirAll(filepath.Dir(s.Sock), 0o700); err != nil {
		logf("%v", err)
		return 1
	}
	os.Chmod(filepath.Dir(s.Sock), 0o700)
	os.Remove(s.Sock)
	l, err := net.Listen("unix", s.Sock)
	if err != nil {
		logf("listen %s: %v", s.Sock, err)
		return 1
	}
	os.Chmod(s.Sock, 0o600)
	defer os.Remove(s.Sock)
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go relay(c, &s)
		}
	}()

	sig := make(chan os.Signal, 2)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	signal.Ignore(syscall.SIGHUP)
	cmd := runscCmd(&s, "run", "-bundle", filepath.Join(data, "bundle"), s.ID)
	cmd.Stdout, cmd.Stderr, cmd.Env = os.Stdout, os.Stderr, os.Environ()
	if err := cmd.Start(); err != nil {
		logf("start runsc: %v", err)
		return 1
	}
	logf("runsc pid %d", cmd.Process.Pid)
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		logf("runsc exited: %v", err)
	case <-sig:
		// SIGTERM reaches Podman through the sandbox's control channel, so it closes its store before the sandbox ends.
		logf("stopping: SIGTERM to the engine")
		runscCmd(&s, "kill", s.ID, "TERM").Run()
		select {
		case err := <-done:
			logf("runsc exited: %v", err)
		case <-time.After(60 * time.Second):
			logf("no exit 60 s after SIGTERM, killing")
			hardKill(&s)
			cmd.Process.Kill()
			<-done
		}
	}
	l.Close()
	runscCmd(&s, "delete", "--force", s.ID).Run()
	return 0
}

// relay connects a client of the unix socket to Podman's API socket inside the sandbox: `podman system dial-stdio`, run by
// `runsc exec`, copies its stdin and stdout to that socket. A client closing its side ends the stream, and the other way round.
func relay(c net.Conn, s *engineState) {
	defer c.Close()
	cmd := runscCmd(s, "exec", s.ID, "/usr/bin/podman", "--url", "unix:///run/podman/podman.sock", "system", "dial-stdio")
	in, err := cmd.StdinPipe()
	if err != nil {
		return
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return
	}
	if err := cmd.Start(); err != nil {
		return
	}
	go func() {
		io.Copy(in, c)
		in.Close()
	}()
	io.Copy(c, out)
	c.Close()
	cmd.Process.Kill()
	cmd.Wait()
}
