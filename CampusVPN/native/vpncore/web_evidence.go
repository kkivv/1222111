package main

import (
	"crypto/sha256"
	"crypto/x509"
	"fmt"
	"strings"
	"time"
)

// Android 3.6.2 config/app.json and the two user-supplied C.4.1 reports.
const gatewayKey = "7b51f697abc8032ab60c2b4f126baee0956eb55c3fd2df31eecbdae4aec7945d"
const gatewayLeaf = "2918e2a4016745b007537aabf0ea743da1c2e015671c584406a9dbd740d169b8"

func matchesGateway(der []byte, now time.Time, leaf, key string) bool {
	cert, err := x509.ParseCertificate(der)
	return err == nil && !now.Before(cert.NotBefore) && !now.After(cert.NotAfter) &&
		fmt.Sprintf("%x", sha256.Sum256(cert.Raw)) == leaf &&
		fmt.Sprintf("%x", sha256.Sum256(cert.RawSubjectPublicKeyInfo)) == key
}

func androidMatch(host, digest string) string {
	switch host {
	case "jwglxt.jhc.cn", "lc.jhc.cn", "djewt.jhc.cn", "jyw.jhc.cn", "cgyy.jhc.cn", "ai.jhc.cn":
		if digest == gatewayKey {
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

type webDial struct {
	summary  string
	tunnelID uint64
}

func (s *nativeSession) recordDial(host, path string, ok, tunnelHTTPS bool, elapsed time.Duration) {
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
		s.routes = make(map[string]webDial)
	}
	dial := webDial{summary: fmt.Sprintf("%d · %s · %d ms", s.sequence, path, elapsed.Milliseconds())}
	if ok && tunnelHTTPS {
		dial.tunnelID = s.sequence
	}
	s.routes[host] = dial
}

func lastDial(id uint64, host string) webDial {
	if s := lookup(id); s != nil {
		s.routeMu.Lock()
		defer s.routeMu.Unlock()
		return s.routes[host]
	}
	return webDial{}
}
