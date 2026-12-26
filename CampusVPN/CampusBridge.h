#pragma once
int WebCertificateReport(const char *, int, const char *, char *, int);
int WebLastDial(long long, const char *, char *, int);
long long VpnCreate(void);
int VpnSetProfile(long long, char *, int);
int VpnConnect(long long, char *, int);
int VpnProxyInfo(long long, char *, int);
int VpnFailureStage(long long, char *, int);
int VpnCancel(long long);
int VpnRelease(long long);
int VpnStatus(long long);
int VpnRefreshNodes(long long);
