package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// The engine sees only the share (gvisor-windows ADR 0018), so a bind of a Windows folder outside it fails in the engine with
// "statfs /mnt/c/...: no such file or directory", which does not say why. The launcher is not on the API path (runsc relays the
// pipe), but it is the parent of every client call it wraps, compose included: after a failed call it reads what the engine
// logged during the call (Podman logs each failed request) and names the folder that is outside the share.

// logMark is the engine's current logs (the newest start's .out and .err) and their sizes before a client call.
type logMark map[string]int64

func engineLogMark(in *instance) logMark {
	files, _ := filepath.Glob(filepath.Join(in.path("logs"), "engine-*"))
	if len(files) == 0 {
		return nil
	}
	sort.Strings(files) // the stamp in the name sorts by time
	stem := strings.TrimSuffix(files[len(files)-1], filepath.Ext(files[len(files)-1]))
	m := logMark{}
	for _, f := range files {
		if st, err := os.Stat(f); err == nil && strings.TrimSuffix(f, filepath.Ext(f)) == stem {
			m[f] = st.Size()
		}
	}
	return m
}

// since returns what the logs gained after the mark (at most 1 MB each).
func (m logMark) since() string {
	var b strings.Builder
	for name, off := range m {
		f, err := os.Open(name)
		if err != nil {
			continue
		}
		if _, err := f.Seek(off, io.SeekStart); err == nil {
			io.Copy(&b, io.LimitReader(f, 1<<20))
		}
		f.Close()
	}
	return b.String()
}

var missingBind = regexp.MustCompile(`statfs (/mnt/([a-z])(/[^"\n]*?)?): no such file or directory`)

// shareHints are the lines to print for the bind sources in log that are missing because they lie outside share (a Windows
// path, "" when the engine runs without one). A missing path inside the share is a plain missing folder: no hint.
func shareHints(log, share string) []string {
	shareGuest := ""
	if len(share) >= 2 && share[1] == ':' {
		shareGuest = strings.ToLower("/mnt/" + share[:1] + strings.ReplaceAll(strings.TrimRight(share[2:], `\`), `\`, "/"))
	}
	seen := map[string]bool{}
	var out []string
	for _, m := range missingBind.FindAllStringSubmatch(log, -1) {
		guest := m[1]
		if seen[guest] {
			continue
		}
		seen[guest] = true
		lg := strings.ToLower(guest)
		if shareGuest != "" && (lg == shareGuest || strings.HasPrefix(lg, shareGuest+"/")) {
			continue
		}
		win := strings.ToUpper(m[2]) + ":" + strings.ReplaceAll(m[3], "/", `\`)
		if m[3] == "" {
			win += `\`
		}
		if share == "" {
			out = append(out, fmt.Sprintf("podman-portable: %s cannot be bound: the engine runs without a shared folder and sees no Windows folder. "+
				"Share a folder that holds it: podman-portable stop, then podman-portable start --share <folder>", win))
		} else {
			out = append(out, fmt.Sprintf("podman-portable: %s cannot be bound: it is outside the shared folder %s, the only Windows folder the engine sees. "+
				"Share a folder that holds it: podman-portable stop, then podman-portable start --share <folder>", win, share))
		}
	}
	return out
}
