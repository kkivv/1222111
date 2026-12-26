package main

import (
	"crypto/sha256"
	"fmt"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestWebEvidence(t *testing.T) {
	server := httptest.NewTLSServer(nil)
	defer server.Close()
	c := server.Certificate()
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
	s.recordDial("xgxt.jhc.cn", "隧道", true)
	s.recordDial("evil.test", "直连", true)
	if lastDial(id, "xgxt.jhc.cn") != "1 · 隧道" || lastDial(id, "evil.test") != "" {
		t.Fatal("route isolation")
	}
}
