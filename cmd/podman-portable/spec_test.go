package main

import (
	"reflect"
	"strings"
	"testing"
)

func TestProxyEnv(t *testing.T) {
	const internal = "localhost,127.0.0.1,::1,10.0.2.2,10.0.2.15,host.containers.internal,gateway.containers.internal"
	for _, c := range []struct {
		name string
		env  map[string]string
		want []string
	}{
		{"nothing set", nil, nil},
		{"only no_proxy", map[string]string{"NO_PROXY": "corp.example"}, nil},
		{"only lowercase https", map[string]string{"https_proxy": "http://p:1"},
			[]string{"HTTPS_PROXY=http://p:1", "https_proxy=http://p:1", "NO_PROXY=" + internal, "no_proxy=" + internal}},
		{"uppercase wins", map[string]string{"HTTP_PROXY": "http://up:1", "http_proxy": "http://low:1", "FTP_PROXY": "ftp://f:2"},
			[]string{"HTTP_PROXY=http://up:1", "http_proxy=http://up:1", "FTP_PROXY=ftp://f:2", "ftp_proxy=ftp://f:2", "NO_PROXY=" + internal, "no_proxy=" + internal}},
		{"no_proxy merged and de-duplicated, user's first", map[string]string{"http_proxy": "http://p:1", "no_proxy": "corp.example, localhost,.lan", "NO_PROXY": ""},
			[]string{"HTTP_PROXY=http://p:1", "http_proxy=http://p:1",
				"NO_PROXY=corp.example,localhost,.lan,127.0.0.1,::1,10.0.2.2,10.0.2.15,host.containers.internal,gateway.containers.internal",
				"no_proxy=corp.example,localhost,.lan,127.0.0.1,::1,10.0.2.2,10.0.2.15,host.containers.internal,gateway.containers.internal"}},
	} {
		got := proxyEnv(func(k string) string { return c.env[k] })
		if !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
}

func TestRedactURL(t *testing.T) {
	for in, want := range map[string]string{
		"http://u:p@proxy:3128":     "http://***@proxy:3128",
		"http://u:p@w@proxy:3128/x": "http://***@proxy:3128/x",
		"http://proxy:3128":         "http://proxy:3128",
		"u:p@proxy:3128":            "***@proxy:3128",
		"http://proxy/a@b":          "http://proxy/a@b",
	} {
		if got := redactURL(in); got != want {
			t.Errorf("redactURL(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestLoopbackProxyWarnings(t *testing.T) {
	get := func(env map[string]string) func(string) string { return func(k string) string { return env[k] } }
	for _, v := range []string{"http://127.0.0.1:3128", "localhost:3128", "http://u:secret@LOCALHOST:8080", "http://[::1]:3128", "http://127.1.2.3"} {
		w := loopbackProxyWarnings(get(map[string]string{"https_proxy": v}))
		if len(w) != 1 || strings.Contains(w[0], "secret") {
			t.Errorf("%s: warnings %q", v, w)
		}
	}
	for _, v := range []string{"http://192.168.1.5:3128", "http://proxy.corp:8080", "http://u:p@10.0.0.1:1", ""} {
		if w := loopbackProxyWarnings(get(map[string]string{"HTTP_PROXY": v})); len(w) != 0 {
			t.Errorf("%s: warnings %q", v, w)
		}
	}
}
