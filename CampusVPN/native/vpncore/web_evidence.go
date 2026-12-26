package main

import (
	"crypto/sha256"
	"crypto/x509"
	"fmt"
	"strings"
	"time"
)

// Diagnostic reference only, from Android 3.6.2 config/app.json. Never a trust anchor.
func androidMatch(host, digest string) string {
	switch host {
	case "jwglxt.jhc.cn", "lc.jhc.cn", "djewt.jhc.cn", "jyw.jhc.cn", "cgyy.jhc.cn", "ai.jhc.cn":
		if digest == "7b51f697abc8032ab60c2b4f126baee0956eb55c3fd2df31eecbdae4aec7945d" {
			return "匹配"
		}
		return "不匹配"
	}
	return "未配置"
}

func certificateReport(der []byte, host string) string {
	c, err := x509.ParseCertificate(der)
	if err != nil {
		return "证书解析失败"
	}
	match := "不匹配"
	if c.VerifyHostname(host) == nil {
		match = "匹配"
	}
	spki := fmt.Sprintf("%x", sha256.Sum256(c.RawSubjectPublicKeyInfo))
	names := c.DNSNames
	if len(names) > 12 {
		names = append(names[:12:12], "…")
	}
	return fmt.Sprintf("主体 %q\n签发者 %q\nSAN %q · 域名%s\n有效期 %s 至 %s\n安卓 SPKI %s\nSPKI SHA256 %s\n证书 SHA256 %x",
		c.Subject.CommonName, c.Issuer.String(), names, match,
		c.NotBefore.UTC().Format(time.RFC3339), c.NotAfter.UTC().Format(time.RFC3339),
		androidMatch(host, spki), spki, sha256.Sum256(der))
}

func (s *nativeSession) recordDial(host, path string, ok bool) {
	if !strings.HasSuffix(host, ".jhc.cn") || len(host) > 253 || strings.ContainsAny(host, "/?#@ \r\n") {
		return
	}
	if !ok {
		path += "失败"
	}
	s.routeMu.Lock()
	defer s.routeMu.Unlock()
	s.sequence++
	if s.routes == nil || len(s.routes) >= 64 {
		s.routes = make(map[string]string)
	}
	s.routes[host] = fmt.Sprintf("%d · %s", s.sequence, path)
}

func lastDial(id uint64, host string) string {
	if s := lookup(id); s != nil {
		s.routeMu.Lock()
		defer s.routeMu.Unlock()
		return s.routes[host]
	}
	return ""
}
