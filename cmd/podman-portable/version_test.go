package main

import "testing"

func TestNewerVersion(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"v0.5.0", "v0.4.0", true},
		{"v0.4.0", "v0.5.0", false},
		{"v0.4.0", "v0.4.0", false},
		{"v0.10.0", "v0.9.0", true},
		{"v1.0.0", "v0.99.99", true},
		{"v0.5.0", "v0.5.0-rc.1", true},
		{"v0.5.0-rc.1", "v0.5.0", false},
		{"v0.4.1-ci", "v0.4.0", true},
		{"dev-abc12345", "v0.4.0", false},
		{"v0.5.0", "dev-abc12345", false},
		{"v0.5.0", "", false},
	} {
		if got := newerVersion(c.a, c.b); got != c.want {
			t.Errorf("newerVersion(%q, %q) = %v, want %v", c.a, c.b, got, c.want)
		}
	}
}

func TestNatDNSOf(t *testing.T) {
	if got := natDNSOf([]string{"--rootless", "--nat-dns=10.0.0.2:53"}); got != "10.0.0.2:53" {
		t.Errorf("got %q", got)
	}
	if got := natDNSOf([]string{"--rootless"}); got != "" {
		t.Errorf("got %q", got)
	}
}
