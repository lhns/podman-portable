package main

import (
	"reflect"
	"testing"
)

func TestStoreCheckLines(t *testing.T) {
	for _, c := range []struct {
		name, body string
		want       []string
	}{
		{"clean", `{"Errors":false,"Layers":null,"RemovedLayers":null}`, nil},
		{"images", `{"Errors":true,"RemovedLayers":["l1"],"RemovedImages":{"abcdef0123456789":["docker.io/library/alpine:3.20"],"fedcba9876543210":[]}}`, []string{
			"podman-portable: removed damaged image docker.io/library/alpine:3.20 left by an older version (pull it again)",
			"podman-portable: removed damaged image fedcba987654 left by an older version (pull it again)"}},
		{"layers only", `{"Errors":true,"RemovedLayers":["l1","l2"]}`, []string{"podman-portable: removed 2 damaged layers left by an older version"}},
	} {
		got, err := storeCheckLines([]byte(c.body))
		if err != nil || !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %q, %v; want %q", c.name, got, err, c.want)
		}
	}
	if _, err := storeCheckLines([]byte("nope")); err == nil {
		t.Error("garbage parsed")
	}
}
