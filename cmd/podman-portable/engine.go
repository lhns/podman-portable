package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// engineState is what start leaves in <data>\engine.json for stop, status and uninstall.
type engineState struct {
	PID     int    `json:"pid"`
	ID      string `json:"id"`
	Pipe    string `json:"pipe"`
	Sock    string `json:"sock"`
	Driver  string `json:"driver"`
	Share   string `json:"share,omitempty"`
	Runsc   string `json:"runsc"`
	Version string `json:"version"`
}

func (i *instance) loadState() *engineState {
	raw, err := os.ReadFile(i.path("engine.json"))
	if err != nil {
		return nil
	}
	var s engineState
	if json.Unmarshal(raw, &s) != nil {
		return nil
	}
	return &s
}

// running returns the state if the instance's runsc.exe is alive.
func (i *instance) running() *engineState {
	s := i.loadState()
	if s == nil || !isRunsc(s.PID) {
		return nil
	}
	return s
}

func printConnect(i *instance, s *engineState) {
	fmt.Printf("  podman:  podman system connection add --default %s %s\n", i.id, socketURL(s.Sock))
	fmt.Printf("  docker:  DOCKER_HOST=npipe:////./pipe/%s   (PowerShell: $env:DOCKER_HOST = 'npipe:////./pipe/%s')\n", s.Pipe, s.Pipe)
	fmt.Printf("  data:    %s\n", i.data)
}

// attach says the engine already runs (the answer to every second start, from any copy of the exe) and how to connect.
func attach(in *instance, s *engineState) {
	fmt.Printf("podman-portable: the engine already runs (pid %d, started by version %s); nothing started\n", s.PID, s.Version)
	if s.Version != version {
		fmt.Printf("  note: this is version %s; the running engine is %s. To upgrade: podman-portable stop, then start\n", version, s.Version)
	}
	printConnect(in, s)
}

func cmdStart(home string, o *options) (int, error) {
	in := newInstance(home)
	if err := os.MkdirAll(in.data, 0o755); err != nil {
		return 1, err
	}
	// One engine per user: a per-user mutex serializes starts from any copy of the exe; a second start waits, then finds the
	// engine running and only reports it. The pipe is the last guard (an engine whose state file is gone).
	release, err := userLock(15 * time.Minute)
	if err != nil {
		return 1, err
	}
	defer release()
	if s := in.running(); s != nil {
		attach(in, s)
		return 0, nil
	}
	if pipeExists(in.pipe) {
		return 1, fmt.Errorf(`the pipe \.\pipe\%s exists but no engine is recorded in %s; end the runsc.exe process of this user, then start again`, in.pipe, in.data)
	}
	driverFile := in.path("driver")
	if b, err := os.ReadFile(driverFile); err == nil && strings.TrimSpace(string(b)) != o.driver {
		have := strings.TrimSpace(string(b))
		return 1, fmt.Errorf("the data folder %s was made with the %s driver; pass --storage-driver %s or delete the folder", in.data, have, have)
	}
	payload, err := ensurePayload(home)
	if err != nil {
		return 1, err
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
	spec, err := json.MarshalIndent(engineSpec(in.id, filepath.Join(payload, "podman.erofs"), storage, share, o.driver), "", " ")
	if err != nil {
		return 1, err
	}
	if err := os.WriteFile(filepath.Join(bundle, "config.json"), spec, 0o644); err != nil {
		return 1, err
	}
	// The socket for the podman client lives in a folder only this user can enter.
	os.Remove(in.sock)
	if err := restrictToUser(sockDir, os.Getenv("USERNAME")); err != nil {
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
	cmd := exec.Command(runsc, runscArgs(bundle, in.id, in.pipe, in.sock, extra)...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = nil, outF, errF // no handle of ours is inherited
	cmd.Env = os.Environ()                              // WINSTUB_* and the like pass through
	detach(cmd)
	if err := cmd.Start(); err != nil {
		return 1, err
	}
	st := engineState{PID: cmd.Process.Pid, ID: in.id, Pipe: in.pipe, Sock: in.sock, Driver: o.driver, Share: share, Runsc: runsc, Version: version}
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
			printConnect(in, &st)
			return 0, nil
		}
	}
	killTree(st.PID)
	return 1, fmt.Errorf("the engine did not answer within %d s; see %s", o.timeout, logs)
}

// ping asks the engine's API on the unix socket (the relay to the sandbox) whether it is up.
func ping(sock string) bool {
	c := &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{
		DisableKeepAlives: true,
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", sock)
		}}}
	r, err := c.Get("http://engine/_ping")
	if err != nil {
		return false
	}
	defer r.Body.Close()
	io.Copy(io.Discard, r.Body)
	return r.StatusCode == 200
}

func cmdStop(home string) (int, error) {
	in := newInstance(home)
	s := in.running()
	if s == nil {
		fmt.Printf("podman-portable: %s not running\n", in.name)
		os.Remove(in.path("engine.json"))
		return 0, nil
	}
	// SIGTERM first (runsc kill reaches init through the sandbox's control pipe), so podman closes its store; a hard kill is the fallback.
	exec.Command(s.Runsc, "kill", s.ID, "TERM").Run()
	if !waitExit(s.PID, 60*time.Second) {
		fmt.Println("podman-portable: no exit 60 s after SIGTERM, killing")
		killTree(s.PID)
		waitExit(s.PID, 30*time.Second)
	}
	os.Remove(in.path("engine.json"))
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
	fmt.Printf("podman-portable: running (pid %d, version %s), pipe \\\\.\\pipe\\%s\n", s.PID, s.Version, s.Pipe)
	if s.Version != version {
		fmt.Printf("  note: this exe is version %s; to upgrade: podman-portable stop, then start\n", version)
	}
	printConnect(in, s)
	return 0, nil
}

func cmdLogs(home string, o *options) (int, error) {
	in := newInstance(home)
	logs := in.path("logs")
	files, _ := filepath.Glob(filepath.Join(logs, "engine-*"))
	if len(files) == 0 {
		return 1, fmt.Errorf("no logs in %s", logs)
	}
	sort.Strings(files)
	// The newest start: its .err and .out share a timestamp.
	last := files[len(files)-1]
	stem := strings.TrimSuffix(last, filepath.Ext(last))
	var cur []string
	for _, f := range files {
		if strings.TrimSuffix(f, filepath.Ext(f)) == stem {
			cur = append(cur, f)
		}
	}
	offsets := map[string]int64{}
	for _, f := range cur {
		fmt.Printf("==> %s <==\n", f)
		for _, l := range tailLines(f, o.lines) {
			fmt.Println(l)
		}
		if st, err := os.Stat(f); err == nil {
			offsets[f] = st.Size()
		}
	}
	for o.follow {
		time.Sleep(time.Second)
		for _, f := range cur {
			fh, err := os.Open(f)
			if err != nil {
				continue
			}
			fh.Seek(offsets[f], io.SeekStart)
			n, _ := io.Copy(os.Stdout, fh)
			offsets[f] += n
			fh.Close()
		}
	}
	return 0, nil
}

func tailLines(path string, n int) []string {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	var ring []string
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	for sc.Scan() {
		ring = append(ring, sc.Text())
		if len(ring) > n {
			ring = ring[1:]
		}
	}
	return ring
}

func cmdUninstall(home string, o *options) (int, error) {
	if newInstance(home).running() != nil {
		return 1, fmt.Errorf("the engine is running; stop it first (podman-portable stop)")
	}
	es, _ := os.ReadDir(home)
	for _, e := range es {
		if e.Name() == "instances" || e.Name() == "unpack.lock" {
			continue
		}
		fmt.Println("removing", filepath.Join(home, e.Name()))
		if err := os.RemoveAll(filepath.Join(home, e.Name())); err != nil {
			return 1, err
		}
	}
	if o.purge {
		fmt.Println("removing", filepath.Join(home, "instances"))
		if err := os.RemoveAll(filepath.Join(home, "instances")); err != nil {
			return 1, err
		}
		os.RemoveAll(home)
	} else {
		fmt.Println("kept the data folder (images, containers, volumes) in", filepath.Join(home, "instances"), "; --purge-data deletes it")
	}
	fmt.Println("delete podman-portable.exe (or the folder of the zip) yourself; it cannot remove what it runs from")
	return 0, nil
}
