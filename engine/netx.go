package musicflow

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	_ "embed"
	"encoding/pem"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

// Shared HTTP plumbing.
//
// Running as a bundled binary on Android differs from desktop in two ways that
// both break every outbound request while loopback keeps working: there is no
// /etc/resolv.conf, so Go finds no nameserver, and there is no PEM trust store,
// so TLS verification fails. Both are addressed here.

//go:embed cacert.pem
var caBundle []byte

var (
	rootOnce sync.Once
	rootPool *x509.CertPool
)

// trustPool returns the certificate pool used for outbound TLS.
//
// The embedded Mozilla bundle is the baseline so a phone always has usable
// roots. The device store is merged in when readable, which keeps custom or
// corporate authorities working.
func trustPool() *x509.CertPool {
	rootOnce.Do(func() {
		pool := x509.NewCertPool()
		if !pool.AppendCertsFromPEM(caBundle) {
			// Impossible in practice (the file is embedded), but fall back to
			// the system store rather than trusting nothing.
			if sys, err := x509.SystemCertPool(); err == nil && sys != nil {
				rootPool = sys
				return
			}
		}
		for _, block := range systemCerts() {
			pool.AppendCertsFromPEM(block)
		}
		rootPool = pool
	})
	return rootPool
}

// systemCerts collects the device trust store as PEM blocks.
//
// Android stores one DER file per certificate under a directory; desktop
// distributions ship a single PEM bundle. Both shapes are handled.
func systemCerts() [][]byte {
	var out [][]byte
	for _, path := range []string{
		"/etc/ssl/certs/ca-certificates.crt",
		"/etc/pki/tls/certs/ca-bundle.crt",
		"/system/etc/security/cacerts",
	} {
		info, err := os.Stat(path)
		if err != nil {
			continue
		}
		if !info.IsDir() {
			if raw, rerr := os.ReadFile(path); rerr == nil {
				out = append(out, raw)
			}
			continue
		}
		entries, derr := os.ReadDir(path)
		if derr != nil {
			continue
		}
		for _, e := range entries {
			raw, rerr := os.ReadFile(path + "/" + e.Name())
			if rerr != nil {
				continue
			}
			if strings.Contains(string(raw), "BEGIN CERTIFICATE") {
				out = append(out, raw)
				continue
			}
			// DER: re-armour so the pool can consume it.
			if cert, perr := x509.ParseCertificate(raw); perr == nil {
				out = append(out, pem.EncodeToMemory(&pem.Block{
					Type: "CERTIFICATE", Bytes: cert.Raw,
				}))
			}
		}
	}
	return out
}

// dnsServers returns the nameservers to use, in priority order.
//
// MUSICFLOW_DNS is set by the client on Android, where the OS provides no
// resolver configuration to a bundled binary.
func dnsServers() []string {
	if v := strings.TrimSpace(os.Getenv("MUSICFLOW_DNS")); v != "" {
		var out []string
		for _, s := range strings.Split(v, ",") {
			s = strings.TrimSpace(s)
			if s == "" {
				continue
			}
			if !strings.Contains(s, ":") {
				s += ":53"
			}
			out = append(out, s)
		}
		if len(out) > 0 {
			return out
		}
	}
	return []string{"223.5.5.5:53", "119.29.29.29:53", "1.1.1.1:53"}
}

// sharedResolver resolves names through the servers above.
//
// PreferGo is required: the cgo resolver would consult the very system
// configuration that is missing on Android.
var resolverOnce sync.Once

func sharedResolver() *net.Resolver {
	return &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var lastErr error
			for _, server := range dnsServers() {
				conn, err := (&net.Dialer{Timeout: 4 * time.Second}).DialContext(ctx, network, server)
				if err == nil {
					return conn, nil
				}
				lastErr = err
			}
			return nil, lastErr
		},
	}
}

// lookupHost resolves a name with the same resolver the HTTP client uses.
//
// The diagnostic endpoint calls this rather than net.LookupHost so the report
// reflects what requests actually do.
func lookupHost(ctx context.Context, host string) ([]string, error) {
	return sharedResolver().LookupHost(ctx, host)
}

// newTransport builds a transport that resolves and validates outbound TLS
// without relying on system configuration.
func newTransport() *http.Transport {
	d := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second, Resolver: sharedResolver()}
	return &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		DialContext:           d.DialContext,
		TLSClientConfig:       &tls.Config{RootCAs: trustPool(), MinVersion: tls.VersionTLS12},
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          32,
		IdleConnTimeout:       60 * time.Second,
		TLSHandshakeTimeout:   12 * time.Second,
		ExpectContinueTimeout: 1 * time.Second,
	}
}

// sharedTransport is built once and reused by every internal client.
//
// Building a transport per request meant a fresh connection pool each time: a
// search fans out to five platforms and a scroll can trigger that repeatedly,
// so connections were opened and then abandoned instead of being reused.
var (
	transportOnce sync.Once
	outbound      *http.Transport
)

func sharedTransport() *http.Transport {
	transportOnce.Do(func() { outbound = newTransport() })
	return outbound
}

// newHTTPClient returns a client using the shared transport. Only the timeout
// differs between callers.
func newHTTPClient(timeout time.Duration) *http.Client {
	return &http.Client{Timeout: timeout, Transport: sharedTransport()}
}

// InstallGlobalTransport routes every HTTP client in the process through the
// resolver- and trust-aware transport.
//
// Must run before any request is made. Clients that supply their own Transport
// keep it; the point is to catch the many that do not.
func InstallGlobalTransport() {
	http.DefaultTransport = sharedTransport()
	http.DefaultClient = &http.Client{Transport: http.DefaultTransport}
}

// warmTrustPool parses the bundle once at startup.
//
// Avoids paying the parse cost on the first request, which happens while the
// user is waiting for the home page.
func warmTrustPool() {
	_ = trustPool()
	resolverOnce.Do(func() {})
}