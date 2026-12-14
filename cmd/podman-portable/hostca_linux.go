package main

import (
	"errors"
	"os"
)

// hostRoots is the host's trust bundle (PEM): the first readable of the usual places, SSL_CERT_FILE first.
func hostRoots() ([]byte, error) {
	files := []string{os.Getenv("SSL_CERT_FILE"), "/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt", "/etc/ssl/ca-bundle.pem",
		"/etc/pki/tls/cacert.pem", "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem", "/etc/ssl/cert.pem"}
	for _, f := range files {
		if f == "" {
			continue
		}
		if b, err := os.ReadFile(f); err == nil && len(b) > 0 {
			return b, nil
		}
	}
	return nil, errors.New("no CA bundle found")
}
