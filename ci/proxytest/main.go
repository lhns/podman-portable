// proxytest: the test servers of the proxy CI jobs (ci/proxy-test.ps1, ci/proxy-test.sh). Library code does the work.
//
//	certs <dir> <ip>                          the interception CA, the registry CA and the registry's certificate
//	proxy -listen ip:port -ca dir -log file   forward proxy that intercepts every TLS connection
//	registry -listen ip:port -cert c -key k   an in-memory registry over TLS
//	save <ref> <tar>                          an image (linux/amd64) as a docker-archive tar, for `podman load`
package main

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"flag"
	"fmt"
	"log"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/elazarl/goproxy"
	"github.com/google/go-containerregistry/pkg/crane"
	"github.com/google/go-containerregistry/pkg/registry"
	v1 "github.com/google/go-containerregistry/pkg/v1"
)

func main() {
	if len(os.Args) < 2 {
		log.Fatal("usage: proxytest certs|proxy|registry|save ...")
	}
	var err error
	switch os.Args[1] {
	case "certs":
		if len(os.Args) != 4 {
			log.Fatal("usage: proxytest certs <dir> <ip>")
		}
		err = certs(os.Args[2], os.Args[3])
	case "proxy":
		err = proxy(os.Args[2:])
	case "registry":
		err = serveRegistry(os.Args[2:])
	case "save":
		if len(os.Args) != 4 {
			log.Fatal("usage: proxytest save <ref> <tar>")
		}
		err = save(os.Args[2], os.Args[3])
	default:
		err = fmt.Errorf("unknown command %q", os.Args[1])
	}
	if err != nil {
		log.Fatal(err)
	}
}

type keyPair struct {
	cert *x509.Certificate
	key  *rsa.PrivateKey
}

func newCert(tmpl *x509.Certificate, parent *keyPair) (*keyPair, []byte, error) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		return nil, nil, err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 100))
	if err != nil {
		return nil, nil, err
	}
	tmpl.SerialNumber = serial
	tmpl.NotBefore = time.Now().Add(-time.Hour)
	tmpl.NotAfter = time.Now().Add(48 * time.Hour)
	signer, signKey := tmpl, key
	if parent != nil {
		signer, signKey = parent.cert, parent.key
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, signer, &key.PublicKey, signKey)
	if err != nil {
		return nil, nil, err
	}
	cert, err := x509.ParseCertificate(der)
	return &keyPair{cert, key}, der, err
}

func writePEM(path, typ string, der []byte) error {
	return os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: typ, Bytes: der}), 0o644)
}

func ca(name string) *x509.Certificate {
	return &x509.Certificate{
		Subject:               pkix.Name{CommonName: name},
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign | x509.KeyUsageDigitalSignature,
	}
}

// certs writes proxy-ca.{crt,key}, registry-ca.crt and registry.{crt,key} (signed by registry-ca) into dir.
func certs(dir, ip string) error {
	addr := net.ParseIP(ip)
	if addr == nil {
		return fmt.Errorf("%q is not an IP address", ip)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	pca, der, err := newCert(ca("proxytest interception CA"), nil)
	if err != nil {
		return err
	}
	if err := writePEM(filepath.Join(dir, "proxy-ca.crt"), "CERTIFICATE", der); err != nil {
		return err
	}
	if err := writePEM(filepath.Join(dir, "proxy-ca.key"), "RSA PRIVATE KEY", x509.MarshalPKCS1PrivateKey(pca.key)); err != nil {
		return err
	}
	rca, der, err := newCert(ca("proxytest registry CA"), nil)
	if err != nil {
		return err
	}
	if err := writePEM(filepath.Join(dir, "registry-ca.crt"), "CERTIFICATE", der); err != nil {
		return err
	}
	leaf, der, err := newCert(&x509.Certificate{
		Subject:     pkix.Name{CommonName: "proxytest registry"},
		KeyUsage:    x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses: []net.IP{addr},
		DNSNames:    []string{"localhost"},
	}, rca)
	if err != nil {
		return err
	}
	if err := writePEM(filepath.Join(dir, "registry.crt"), "CERTIFICATE", der); err != nil {
		return err
	}
	return writePEM(filepath.Join(dir, "registry.key"), "RSA PRIVATE KEY", x509.MarshalPKCS1PrivateKey(leaf.key))
}

// lineLog appends one line per call and writes it at once, so a check can grep the file while the proxy runs.
type lineLog struct {
	mu sync.Mutex
	f  *os.File
}

func (l *lineLog) printf(format string, a ...any) {
	l.mu.Lock()
	defer l.mu.Unlock()
	fmt.Fprintf(l.f, format+"\n", a...)
}

func proxy(args []string) error {
	fs := flag.NewFlagSet("proxy", flag.ExitOnError)
	listen := fs.String("listen", "", "ip:port")
	dir := fs.String("ca", "", "folder with proxy-ca.crt and proxy-ca.key")
	logPath := fs.String("log", "", "request log")
	fs.Parse(args)
	if *listen == "" || *dir == "" || *logPath == "" {
		return fmt.Errorf("proxy needs -listen, -ca and -log")
	}
	pair, err := tls.LoadX509KeyPair(filepath.Join(*dir, "proxy-ca.crt"), filepath.Join(*dir, "proxy-ca.key"))
	if err != nil {
		return err
	}
	if pair.Leaf, err = x509.ParseCertificate(pair.Certificate[0]); err != nil {
		return err
	}
	// goproxy's actions are package variables built from its default CA; rebuild the intercepting one from ours.
	goproxy.GoproxyCa = pair
	goproxy.MitmConnect = &goproxy.ConnectAction{Action: goproxy.ConnectMitm, TLSConfig: goproxy.TLSConfigFromCA(&pair)}
	f, err := os.OpenFile(*logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return err
	}
	reqLog := &lineLog{f: f}
	p := goproxy.NewProxyHttpServer()
	p.OnRequest().HandleConnectFunc(func(host string, ctx *goproxy.ProxyCtx) (*goproxy.ConnectAction, string) {
		reqLog.printf("CONNECT %s", host)
		return goproxy.MitmConnect, host
	})
	// Plain requests, and the requests inside the intercepted tunnels (their URL is https://...).
	p.OnRequest().DoFunc(func(r *http.Request, ctx *goproxy.ProxyCtx) (*http.Request, *http.Response) {
		reqLog.printf("%s %s", r.Method, r.URL)
		return r, nil
	})
	return http.ListenAndServe(*listen, p)
}

func serveRegistry(args []string) error {
	fs := flag.NewFlagSet("registry", flag.ExitOnError)
	listen := fs.String("listen", "", "ip:port")
	cert := fs.String("cert", "", "certificate")
	key := fs.String("key", "", "private key")
	fs.Parse(args)
	if *listen == "" || *cert == "" || *key == "" {
		return fmt.Errorf("registry needs -listen, -cert and -key")
	}
	return http.ListenAndServeTLS(*listen, *cert, *key, registry.New())
}

func save(ref, path string) error {
	img, err := crane.Pull(ref, crane.WithPlatform(&v1.Platform{OS: "linux", Architecture: "amd64"}))
	if err != nil {
		return err
	}
	// The tag written into the tar is ref as given, so `podman load` names the image the way the checks do.
	return crane.Save(img, ref, path)
}
