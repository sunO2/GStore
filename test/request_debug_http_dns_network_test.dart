/// HTTPDNS 域名映射端到端测试（本地 loopback fixture）。
///
/// 覆盖：指定 IPv4 连接且保留原域名 Host 头；IPv4 失败回退 IPv6；
/// HTTPS 经 `SecureSocket.secure(host: 原域名)` 走映射 IP；全部地址失败
/// 返回结构化错误（含映射信息）。`HttpOverrides.global = null` 解除
/// `flutter_test` 默认的网络拦截，仅用于本文件的 loopback 用例。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/request_debug/debug_models.dart';
import 'package:gstore/core/request_debug/debug_sender.dart';

void main() {
  setUp(() {
    HttpOverrides.global = null;
  });

  test('HTTPDNS 指定 IPv4：连接映射 IP，Host 头保留原域名', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    String? host;
    String? path;
    server.listen((req) async {
      host = req.headers.host;
      path = req.uri.path;
      req.response.write('mapped-ok');
      await req.response.close();
    });
    final sender = DebugSender();
    final res = await sender.send(
      method: 'GET',
      url: 'http://mapped.invalid:$port/hello',
      httpDns: const DebugHttpDnsConfig(
        enabled: true,
        entries: <DebugHttpDnsEntry>[
          DebugHttpDnsEntry(domain: 'mapped.invalid', ipv4: '127.0.0.1'),
        ],
      ),
    );
    await server.close(force: true);
    sender.close();
    expect(res.statusCode, 200, reason: res.error);
    expect(res.bodyText, 'mapped-ok');
    // Dart HttpServer 的 headers.host 不包含默认端口，但必须保留原域名。
    expect(host, 'mapped.invalid');
    expect(path, '/hello');
  });

  test('HTTPDNS 配置未启用时不拦截：IP 字面量请求照常成功', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    server.listen((req) async {
      req.response.write('direct-ok');
      await req.response.close();
    });
    final sender = DebugSender();
    final res = await sender.send(
      method: 'GET',
      url: 'http://127.0.0.1:$port/',
      httpDns: const DebugHttpDnsConfig(
        enabled: false,
        entries: <DebugHttpDnsEntry>[
          DebugHttpDnsEntry(domain: '127.0.0.1', ipv4: '10.0.0.1'),
        ],
      ),
    );
    await server.close(force: true);
    sender.close();
    expect(res.statusCode, 200, reason: res.error);
    expect(res.bodyText, 'direct-ok');
  });

  test('HTTPDNS IPv4 连接失败自动回退 IPv6', () async {
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv6, 0);
    } catch (_) {
      // 当前环境无 IPv6 loopback：跳过，不产生假失败。
      return;
    }
    final port = server.port;
    server.listen((req) async {
      req.response.write('v6-ok');
      await req.response.close();
    });
    final sender = DebugSender();
    final res = await sender.send(
      method: 'GET',
      url: 'http://dual.invalid:$port/',
      timeout: const Duration(seconds: 10),
      httpDns: const DebugHttpDnsConfig(
        enabled: true,
        entries: <DebugHttpDnsEntry>[
          DebugHttpDnsEntry(
            domain: 'dual.invalid',
            ipv4: '127.0.0.1',
            ipv6: '::1',
          ),
        ],
      ),
    );
    await server.close(force: true);
    sender.close();
    expect(res.statusCode, 200, reason: res.error);
    expect(res.bodyText, 'v6-ok');
  });

  test('HTTPDNS HTTPS：映射到指定 IP 后 TLS 仍可用（skipTlsVerify 仅本请求）',
      () async {
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(_selfSignedCertPem))
      ..usePrivateKeyBytes(utf8.encode(_selfSignedKeyPem));
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    final port = server.port;
    String? host;
    server.listen((req) async {
      host = req.headers.host;
      req.response.write('tls-ok');
      await req.response.close();
    });
    final sender = DebugSender();
    final res = await sender.send(
      method: 'GET',
      url: 'https://mapped.invalid:$port/secure',
      skipTlsVerify: true,
      httpDns: const DebugHttpDnsConfig(
        enabled: true,
        entries: <DebugHttpDnsEntry>[
          DebugHttpDnsEntry(domain: 'mapped.invalid', ipv4: '127.0.0.1'),
        ],
      ),
    );
    await server.close(force: true);
    sender.close();
    expect(res.statusCode, 200, reason: res.error);
    expect(res.bodyText, 'tls-ok');
    expect(host, 'mapped.invalid');
  });

  test('HTTPDNS 全部映射地址失败：返回结构化错误并带映射信息，不抛异常', () async {
    final sender = DebugSender();
    final res = await sender.send(
      method: 'GET',
      url: 'https://dead.invalid:1/',
      timeout: const Duration(milliseconds: 900),
      httpDns: const DebugHttpDnsConfig(
        enabled: true,
        entries: <DebugHttpDnsEntry>[
          DebugHttpDnsEntry(domain: 'dead.invalid', ipv4: '127.0.0.1'),
        ],
      ),
    );
    sender.close();
    expect(res.hasError, isTrue);
    expect(res.error, contains('HTTPDNS'));
    expect(res.error, contains('dead.invalid'));
  });
}

// 测试专用自签名证书（仅用于本地 fixture，非生产信任链；与 sender 测试同一份）。
const String _selfSignedCertPem = '''
-----BEGIN CERTIFICATE-----
MIIDGjCCAgKgAwIBAgIUYHBgIEXjLd47c20qrdKjOb4LQeIwDQYJKoZIhvcNAQEL
BQAwFDESMBAGA1UEAwwJMTI3LjAuMC4xMB4XDTI2MTAwODIzNDYxNVoXDTM2MTAw
NTIzNDYxNVowFDESMBAGA1UEAwwJMTI3LjAuMC4xMIIBIjANBgkqhkiG9w0BAQEF
AAOCAQ8AMIIBCgKCAQEA1mmLIFMyyHZ0bFrmfML0/FxQSOagRaW2KY0AiC5xp4pN
ifqSMM8C2zlRDdGX0W2PExIs1XH86yrxvvgw/b6EkRnmmhAS8nd9lwRcxOay9qUy
dI1etIlKyiMlUZTJqdeBikCkw4bKFruqIpQ++EOTCd4s4UK26LnFbOCvl3MdE0Rb
ZNYLa+Qz8L38Odl/sa9bpXV7FhE0DMOC/iaToZodtE4BGe+ZbFtvYcFNdpVmD0kW
YFkKmzFZ+tL3E5oUpp4xPlv6td2REzn3s26tbW2NAVUsDxFJYwe7bqSPp8x7SVn/
s8w7YyOD+ptg7nQNtoCu1+NwWBZXD9ZlkjbsUCT+yQIDAQABo2QwYjAdBgNVHQ4E
FgQUkybS5qV0Zhq8uwetPAVPPjv39x4wHwYDVR0jBBgwFoAUkybS5qV0Zhq8uwet
PAVPPjv39x4wDwYDVR0TAQH/BAUwAwEB/zAPBgNVHREECDAGhwR/AAABMA0GCSqG
SIb3DQEBCwUAA4IBAQCvjYMlSxK+eHjT6JwMgCQssF0M2ZYm8kQPz5muUq9P0cFI
H44WHRhs65HhygdNvE2O/NY+f0h9zVRTLJ4v8p3ICUURH+fTn6mzySyys0vytt9O
XcD9Rk2MPWDOcMUhKxyWdFkT9FpyYbNA13eP5LD0fuhVkJdJYtbEkr9nYQn01s+0
d7w2mWJLD1Vu04clyjixPhDMkqFxLwVqMradIrhKmpBEFKwDvYF7ry0BG6ZGo5Vd
9olbAd+Sgi9HBu/HCYv3lmqoFJZFGTXcu0mpV4cECbbhffAtNyqbsDAK4cfxRyZj
5s43NsoWdKfZU3ls8neSzsHM/JC/wi7x05WPqx+d
-----END CERTIFICATE-----
''';

const String _selfSignedKeyPem = '''
-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDWaYsgUzLIdnRs
WuZ8wvT8XFBI5qBFpbYpjQCILnGnik2J+pIwzwLbOVEN0ZfRbY8TEizVcfzrKvG+
+DD9voSRGeaaEBLyd32XBFzE5rL2pTJ0jV60iUrKIyVRlMmp14GKQKTDhsoWu6oi
lD74Q5MJ3izhQrboucVs4K+Xcx0TRFtk1gtr5DPwvfw52X+xr1uldXsWETQMw4L+
JpOhmh20TgEZ75lsW29hwU12lWYPSRZgWQqbMVn60vcTmhSmnjE+W/q13ZETOfez
bq1tbY0BVSwPEUljB7tupI+nzHtJWf+zzDtjI4P6m2DudA22gK7X43BYFlcP1mWS
NuxQJP7JAgMBAAECggEAD4E4BYE5XGQDJ5dr2xzGq33KHnjIS+Zfpbc5ER/5VF9n
cQa0zfZs+J5h8p5enKSQDUB/YSX/ifVOivvr9bAdFQMVo7wYKql3uap1QkCD3jB0
VWz9qroniuDUwNwCDe1JbvkdZmLtDTd1O6U9vSU3JlEHLM5EEiXmQBPVZB3NE0ij
GHMXadh7cqXCV60/hmaY2yAUavOBF+8vH6InlUSx607lavfI+y1Uu/lDblJ4qcLC
MD5673UyKYJnmnR4GVMFBBJLP0yYvPOdspnesQPjyb6HG2MEeNHOjsrFdrZIsq1T
USbvxsSuTOzHLFu1135YDH4sRadA5+by3r7jvHL8awKBgQDiWZdZQbKWHzaP8b2N
KWFcateJ/Zi1r3ThbZCajpGwkKHUENUMieITLsfZp6p1Z6Ac1m3mSotrxtjSLFB8
O3Xwu15KM/Duql8WYFuhjugZ+eiGlpAA/MfR2KBcgNzXeY9r6P4P3czGD40QI5lA
dzTuaWNhoB22E35L13NztFjbjwKBgQDyf6Jro4hhZHSiYAZ0kpRZuVi02tvCFpnG
o9QE09Eg+56GMMTYOUXlFQWH0TpPqz9avCDKPAYztDrn02Vd39IQ5iIW4B8/SLji
xXHZnJsjn9iQccFK7dZuWQV5Mj1N9ha5lDcs/HyYgUsnCcYcb38zlGZbjz2EOxNp
NycgTpW0JwKBgQC7j4WsfpYfc6ngyW5KpLl6vUXxoGSEWOm/Su0CRZVP++k9Mt13
0GG3h5IvN5I2SzIP81eJ9sdk/Zb5QaNH7nWij4BoeHXzLtYwUpRbYXHO5JjbvbOC
PfTOXHU1ccqN+rrvrleoiiB/Fq/LadQ56Q3BaS7i3K0CDVEgQ131yMHA3QKBgEft
gdCplfdFY68SCngjTit65Yvnas2cBIq951JzPZGp8LBe4NQ90LSNUrGhZslgww73
xEYYHcLST7KZqnR4wgdPK4dbfQk5WdWxuP5SDFY5wHO/uhSujS736r6zHynzt3Pe
Oat3TMGzgAYZSREAJVu4RdAcoaOKHkzUFh/oD1F7AoGANgzX8jfjCHWqNym6e6dm
1W9dVz2WZDlvTulc5i6s99PYWZGbYZC/eNSqmt9tYq+ivjtsD4g8QcJmrFRexDXc
uNQqOUT3FcA9aUaldmJY70QxXNiNollzl3hqZQrfjgSmkd2qHNxiJhaPJHjh8R7Y
ffs2whjmSITQ/U3mPC8bdic=
-----END PRIVATE KEY-----
''';
