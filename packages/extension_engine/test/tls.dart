import 'dart:io';

/// A test CA, and a server certificate it signs (key.pem, cert.pem); clients trust ca.pem.
/// Apple's TLS checks (Dart uses them on macOS and iOS) refuse a CA certificate served as the
/// server's own, want serverAuth and a subjectAltName, and drop a certificate that has an
/// extension twice. Everything comes from this config, so no openssl version adds its own
/// defaults (1.1.1 kept the default config's basicConstraints next to an -addext one).
Future<bool> makeCert(Directory dir) async {
  final d = dir.path;
  Future<bool> run(List<String> args) async => (await Process.run('openssl', args, workingDirectory: d)).exitCode == 0;
  await File('$d/test.cnf').writeAsString('''
[req]
distinguished_name = dn
[dn]
[ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = IP:127.0.0.1,DNS:localhost
''');
  final ec = ['-config', 'test.cnf', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes'];
  try {
    return await run(['req', '-x509', ...ec, '-extensions', 'ca', '-days', '2', '-subj', '/CN=Hon test CA',
          '-keyout', 'ca.key', '-out', 'ca.pem']) &&
        await run(['req', '-new', ...ec, '-subj', '/CN=localhost', '-keyout', 'key.pem', '-out', 'server.csr']) &&
        await run(['x509', '-req', '-in', 'server.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-set_serial', '1',
          '-days', '2', '-extfile', 'test.cnf', '-extensions', 'server', '-out', 'cert.pem']);
  } on ProcessException {
    return false;
  }
}
