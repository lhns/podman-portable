package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// engineState is what start leaves in <data>\engine.json for stop, status and uninstall.
type engineState struct {
	PID    int    `json:"pid"`
	ID     string `json:"id"`
	Pipe   string `json:"pipe,omitempty"`
	Sock   string `json:"sock"`
	Driver string `json:"driver"`
	Share  string `json:"share,omitempty"`
	// ShareHandles is --share-handles of the start; "" (also an engine.json of an older build) is short (ADR 0014).
	ShareHandles string `json:"shareHandles,omitempty"`
	// DiskReserve is --disk-reserve of the start; "" (also an engine.json of an older build) is the default.
	DiskReserve string `json:"diskReserve,omitempty"`
	// TextCache is --text-cache-mb of the start; "" (also an engine.json of an older build) is adaptive.
	TextCache string `json:"textCache,omitempty"`
	Runsc     string `json:"runsc"`
	Version   string `json:"version"`
	// Linux: the supervisor (PID) relays Sock into the sandbox with runsc exec; Flags are runsc's global flags.
	Flags []string `json:"flags,omitempty"`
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

// attach says the engine already runs (the answer to every second start, from any copy of the exe) and how to connect.
func attach(in *instance, s *engineState) {
	fmt.Printf("podman-portable: the engine already runs (pid %d, started by version %s); nothing started\n", s.PID, s.Version)
	if s.Version != version {
		fmt.Printf("  note: this is version %s; the running engine is %s. To upgrade: podman-portable upgrade\n", version, s.Version)
	}
	printConnect(in, s)
}

// ping asks the engine's API on the unix socket (the relay to the sandbox) whether it is up.
func ping(sock string) bool {
	r, err := engineClient(sock, 5*time.Second).Get("http://engine/_ping")
	if err != nil {
		return false
	}
	defer r.Body.Close()
	io.Copy(io.Discard, r.Body)
	return r.StatusCode == 200
}

func cmdLogs(home string, in *instance, o *options) (int, error) {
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

func cmdStart(home string, in *instance, o *options) (int, error) {
	// One engine per user and instance (see userLockFor).
	release, err := userLockFor(in)
	if err != nil {
		return 1, err
	}
	defer release()
	if s := in.running(); s != nil {
		return startOrAttach(home, in, s, o)
	}
	return startEngine(home, in, o)
}

// cmdStatusAll is `status`: the default engine as before, plus one line when the android engine runs.
func cmdStatusAll(home string) (int, error) {
	rc, err := cmdStatus(home, newInstance(home, instDefault))
	if s := newInstance(home, instAndroid).running(); s != nil {
		fmt.Printf("podman-portable: android: running (%s %d, version %s); details: podman-portable android status\n", pidWord, s.PID, s.Version)
	}
	return rc, err
}

func cmdStop(home string, in *instance) (int, error) {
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

func cmdUninstall(home string, o *options) (int, error) {
	for _, name := range instanceNames {
		if in := newInstance(home, name); in.running() != nil {
			return 1, fmt.Errorf("the %s is running; stop it first (%s)", in.engineNoun(), in.stopCommand())
		}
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
	fmt.Println(selfHint)
	return 0, nil
}

// runBounded runs a runsc control command (kill, delete) and kills it after 30 s: such a call talks to the sandbox over its
// control channel, and a stalled channel must not hang stop for good.
func runBounded(c *exec.Cmd) error {
	if err := c.Start(); err != nil {
		return err
	}
	t := time.AfterFunc(30*time.Second, func() { c.Process.Kill() })
	defer t.Stop()
	return c.Wait()
}
