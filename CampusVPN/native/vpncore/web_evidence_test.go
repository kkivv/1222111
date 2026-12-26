package main

import (
	"crypto/sha256"
	"fmt"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestWebEvidence(t *testing.T) {
	server := httptest.NewTLSServer(nil)
	defer server.Close()
	c := server.Certificate()
	leaf := fmt.Sprintf("%x", sha256.Sum256(c.Raw))
	key := fmt.Sprintf("%x", sha256.Sum256(c.RawSubjectPublicKeyInfo))
	if !matchesGateway(c.Raw, c.NotBefore, leaf, key) || matchesGateway(c.Raw, c.NotBefore, gatewayLeaf, gatewayKey) ||
		matchesGateway(c.Raw, c.NotBefore, leaf, gatewayKey) || matchesGateway(c.Raw, c.NotBefore, gatewayLeaf, key) ||
		matchesGateway(c.Raw, c.NotBefore.Add(-time.Second), leaf, key) || matchesGateway(c.Raw, c.NotAfter.Add(time.Second), leaf, key) ||
		matchesGateway(nil, c.NotBefore, leaf, key) {
		t.Fatal("gateway pin or validity check")
	}
	r := certificateReport(c.Raw, "xgxt.jhc.cn")
	for _, part := range []string{"域名不匹配", "安卓 SPKI 未配置", fmt.Sprintf("%x", sha256.Sum256(c.RawSubjectPublicKeyInfo)), fmt.Sprintf("%x", sha256.Sum256(c.Raw))} {
		if !strings.Contains(r, part) {
			t.Fatal(part)
		}
	}
	if !strings.Contains(certificateReport(c.Raw, c.DNSNames[0]), "域名匹配") || androidMatch("lc.jhc.cn", "unknown") != "不匹配" || certificateReport(nil, "") != "证书解析失败" {
		t.Fatal("certificate matching")
	}
}

func TestDialIsolation(t *testing.T) {
	id := newNativeSession()
	defer releaseNative(id)
	s := lookup(id)
	s.recordDial("xgxt.jhc.cn", "隧道", true, true, 5*time.Millisecond)
	s.recordDial("evil.test", "直连", true, false, 0)
	dial := lastDial(id, "xgxt.jhc.cn")
	if dial.summary != "1 · 隧道 · 5 ms" || dial.tunnelID != 1 || lastDial(id, "evil.test").summary != "" {
		t.Fatal("route isolation")
	}
	s.recordDial("xgxt.jhc.cn", "隧道", false, true, 0)
	if lastDial(id, "xgxt.jhc.cn").tunnelID != 0 {
		t.Fatal("failed tunnel retained authorization")
	}
	s.recordDial("xgxt.jhc.cn", "直连", true, false, 0)
	if lastDial(id, "xgxt.jhc.cn").tunnelID != 0 {
		t.Fatal("underlay marked as tunnel")
	}
}
