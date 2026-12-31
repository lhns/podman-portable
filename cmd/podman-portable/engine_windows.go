package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// pidWord names the engine's pid in status lines: on Windows it is runsc.exe's.
const pidWord = "pid"

func printConnect(i *instance, s *engineState) {
	fmt.Printf("  podman:  podman system connection add %s%s %s\n", defaultFlag(i), i.id, socketURL(s.Sock))
	fmt.Printf("  docker:  DOCKER_HOST=npipe:////./pipe/%s   (PowerShell: $env:DOCKER_HOST = 'npipe:////./pipe/%s')\n", s.Pipe, s.Pipe)
	fmt.Printf("  data:    %s\n", i.data)
	fmt.Printf("  config:  %s\n", i.path("config"))
}

// userLockFor takes the per-user lock: a per-user mutex serializes starts from any copy of the exe; a second start waits, then
// finds the engine running and only reports it. The pipe is the last guard (an engine whose state file is gone).
func userLockFor(in *instance) (func(), error) {
	if err := os.MkdirAll(in.data, 0o755); err != nil {
		return nil, err
	}
	return userLock(15 * time.Minute)
}

// startEngine starts the engine with the per-user lock held and no engine running. o.payloadDir, o.spec and o.stateVersion
// are only set when an upgrade puts the old engine back.
func startEngine(home string, in *instance, o *options) (int, error) {
	var err error
	if pipeExists(in.pipe) {
		return 1, fmt.Errorf(`the pipe \\.\pipe\%s exists but no engine is recorded in %s; end the runsc.exe process of this user, then start again`, in.pipe, in.data)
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
	runsc := filepath.Join(payload, "runsc.exe")
	storage, logs, bundle := in.path("storage"), in.path("logs"), in.path("bundle")
	sockDir := filepath.Dir(in.sock)
	for _, d := range []string{storage, logs, bundle, sockDir} {
		if err := os.MkdirAll(d, 0o755); err != nil {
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
	os.WriteFile(in.path("share"), []byte(share), 0o644)                  // for the next auto-start (autoStartOptions)
	os.WriteFile(in.path("share-handles"), []byte(o.shareHandles), 0o644) // likewise
	os.WriteFile(in.path("disk-reserve"), []byte(o.diskReserve), 0o644)   // likewise
	os.WriteFile(in.path("text-cache-mb"), []byte(o.textCache), 0o644)    // likewise
	warnIfInTemp(in.data)
	env, configDir, hostCADir, err := engineConfig(in)
	if err != nil {
		return 1, err
	}
	spec := o.spec
	if spec == nil {
		if spec, err = json.MarshalIndent(engineSpec(in.id, filepath.Join(payload, "podman.erofs"), storage, share, o.shareHandles, o.driver, reserveBytes(o.diskReserve), env, configDir, hostCADir, in.extraDevices), "", " "); err != nil {
			return 1, err
		}
	}
	if err := os.WriteFile(filepath.Join(bundle, "config.json"), spec, 0o644); err != nil {
		return 1, err
	}
	// The socket for the podman client lives in a folder only this user can enter.
	os.Remove(in.sock)
	if err := restrictToUser(sockDir); err != nil {
		return 1, fmt.Errorf("restrict %s to the current user: %w", sockDir, err)
	}
	var extra []string
	if e := os.Getenv("RUNSC_EXTRA_FLAGS"); e != "" {
		extra = strings.Fields(e)
	}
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
	cmd := exec.Command(runsc, runscArgs(bundle, in.id, in.pipe, in.sock, in.extraFlags, extra)...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = nil, outF, errF                              // no handle of ours is inherited
	cmd.Env = runscEnv(os.Environ(), o.textCache, filepath.Join(home, "patchcache")) // WINSTUB_* and the like pass through
	detach(cmd)
	if err := cmd.Start(); err != nil {
		return 1, err
	}
	st := engineState{PID: cmd.Process.Pid, ID: in.id, Pipe: in.pipe, Sock: in.sock, Driver: o.driver, Share: share, ShareHandles: o.shareHandles, DiskReserve: o.diskReserve, TextCache: o.textCache, Runsc: runsc, Version: stateVersion(o)}
	sj, _ := json.Marshal(st)
	if err := os.WriteFile(in.path("engine.json"), sj, 0o644); err != nil {
		return 1, err
	}
	fmt.Printf("podman-portable: %s: runsc pid %d, pipe \\\\.\\pipe\\%s\n", in.name, st.PID, in.pipe)
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	deadline := time.Now().Add(secs(o.timeout))
	for time.Now().Before(deadline) {
		select {
		case err := <-exited:
			return 1, fmt.Errorf("runsc exited (%v); see %s", err, logs)
		case <-time.After(3 * time.Second):
		}
		if ping(in.sock) {
			fmt.Println("podman-portable: engine answers")
			storeCheck(in, in.sock)
			printConnect(in, &st)
			removeOldVersions(home)
			return 0, nil
		}
	}
	killTree(st.PID)
	waitExit(st.PID, 30*time.Second) // an upgrade starts the old engine next, which needs the pipe gone
	return 1, fmt.Errorf("the engine did not answer within %d s; see %s", o.timeout, logs)
}

// stopEngine ends the engine with the runsc recorded in its state (the one that started it, whatever version this exe is).
func stopEngine(in *instance, s *engineState) {
	// SIGTERM first (runsc kill reaches init through the sandbox's control pipe), so podman closes its store; a hard kill is the fallback.
	runBounded(exec.Command(s.Runsc, "kill", s.ID, "TERM"))
	if !waitExit(s.PID, 60*time.Second) {
		fmt.Println("podman-portable: no exit 60 s after SIGTERM, killing")
		killTree(s.PID)
		waitExit(s.PID, 30*time.Second)
	}
	os.Remove(in.path("engine.json"))
}

func cmdStatus(home string, in *instance) (int, error) {
	s := in.running()
	if s == nil {
		if in.name == instDefault {
			fmt.Println("podman-portable: the engine is not running")
		} else {
			fmt.Printf("podman-portable: %s is not running\n", in.name)
		}
		return 1, nil
	}
	fmt.Printf("%srunning (%s %d, version %s), pipe \\\\.\\pipe\\%s\n", in.statusHead(), pidWord, s.PID, s.Version, s.Pipe)
	if s.Version != version {
		fmt.Printf("  note: this exe is version %s; to upgrade: podman-portable upgrade\n", version)
	}
	printConnect(in, s)
	return 0, nil
}

// runscEnv is the environment of runsc.exe: env, with WINSTUB_TEXTCACHE_MB set to textCache when that is not "" (it fixes the
// patched-code cache and turns its growth off, gvisor-windows ADR 0066; "" leaves the user's own value), and
// WINSTUB_TEXTCACHE_DIR set to cacheDir unless the user set it (the patched code kept on disk across engine starts,
// gvisor-windows ADR 0067; an empty value turns that off). uninstall deletes cacheDir with the unpacked files.
func runscEnv(env []string, textCache, cacheDir string) []string {
	out := make([]string, 0, len(env)+2)
	dirSet := false
	for _, e := range env {
		u := strings.ToUpper(e) // (Windows names are case-insensitive)
		if textCache != "" && strings.HasPrefix(u, "WINSTUB_TEXTCACHE_MB=") {
			continue
		}
		dirSet = dirSet || strings.HasPrefix(u, "WINSTUB_TEXTCACHE_DIR=")
		out = append(out, e)
	}
	if textCache != "" {
		out = append(out, "WINSTUB_TEXTCACHE_MB="+textCache)
	}
	if !dirSet {
		out = append(out, "WINSTUB_TEXTCACHE_DIR="+cacheDir)
	}
	return out
}
