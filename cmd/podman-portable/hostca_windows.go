package main

import (
	"bytes"
	"encoding/pem"
	"unsafe"

	"golang.org/x/sys/windows"
)

// hostRoots exports the ROOT system store (PEM): the current user's trusted roots, which also lists the machine's, so the CA
// of a TLS-inspecting proxy that IT installed is in it.
func hostRoots() ([]byte, error) {
	name, err := windows.UTF16PtrFromString("ROOT")
	if err != nil {
		return nil, err
	}
	store, err := windows.CertOpenSystemStore(0, name)
	if err != nil {
		return nil, err
	}
	defer windows.CertCloseStore(store, 0)
	var out bytes.Buffer
	var ctx *windows.CertContext
	for {
		// The call frees the previous context when it is passed back.
		if ctx, err = windows.CertEnumCertificatesInStore(store, ctx); err != nil {
			break
		}
		pem.Encode(&out, &pem.Block{Type: "CERTIFICATE", Bytes: unsafe.Slice(ctx.EncodedCert, ctx.Length)})
	}
	if out.Len() == 0 {
		return nil, err
	}
	return out.Bytes(), nil
}
