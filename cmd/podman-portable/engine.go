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
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// engineState is what start leaves in <data>\engine.json for stop, status and uninstall.
type engineState struct {
	PID     int    `json:"pid"`
	ID      string `json:"id"`
	Pipe    string `json:"pipe,omitempty"`
	Sock    string `json:"sock"`
	Driver  string `json:"driver"`
	Share   string `json:"share,omitempty"`
	Runsc   string `json:"runsc"`
	Version string `json:"version"`
	// Linux: the supervisor (PID) forwards Sock to 127.0.0.1:Port, the engine's published API port; Flags are runsc's global flags.
	Port  int      `json:"port,omitempty"`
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
		fmt.Printf("  note: this is version %s; the running engine is %s. To upgrade: podman-portable stop, then start\n", version, s.Version)
	}
	printConnect(in, s)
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
