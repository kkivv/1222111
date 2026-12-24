package proxy

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

// Independent TLS handshakes through the authenticated loopback proxy, with no school traffic.
func TestSequentialCampusHTTPS(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Proxy-Authorization") != "" {
			t.Error("proxy credential leaked to origin")
		}
		fmt.Fprint(w, "campus")
	}))
	defer origin.Close()
	password, realm, _ := credentials()
	proxy, err := Start(context.Background(), func(ctx context.Context, _, address string) (net.Conn, error) {
		if address != "example.com:443" && address != "example.org:443" {
			return nil, errors.New("unexpected target")
		}
		return (&net.Dialer{}).DialContext(ctx, "tcp", origin.Listener.Addr().String())
	}, password, realm)
	if err != nil {
		t.Fatal(err)
	}
	defer proxy.Close()
	local := &url.URL{Scheme: "http", Host: fmt.Sprintf("127.0.0.1:%d", proxy.Port()), User: url.UserPassword("local", password)}
	roots := x509.NewCertPool()
	roots.AddCert(origin.Certificate())
	tr := &http.Transport{Proxy: http.ProxyURL(local), DisableKeepAlives: true,
		TLSClientConfig: &tls.Config{RootCAs: roots, ServerName: "example.com"}}
	client := &http.Client{Transport: tr, Timeout: 5 * time.Second}
	for i := 0; i < 12; i++ {
		host := []string{"example.com", "example.org"}[i%2]
		response, err := client.Get("https://" + host + "/")
		if err != nil {
			t.Fatalf("request %d: %v", i, err)
		}
		data, err := io.ReadAll(response.Body)
		response.Body.Close()
		if err != nil || string(data) != "campus" {
			t.Fatalf("request %d: bad payload", i)
		}
	}
	bad := tr.Clone()
	bad.TLSClientConfig.ServerName = "mismatch.invalid"
	client.Transport = bad
	_, err = client.Get("https://example.com/")
	var mismatch x509.HostnameError
	if !errors.As(err, &mismatch) {
		t.Fatalf("expected hostname verification failure, got %v", err)
	}
}
