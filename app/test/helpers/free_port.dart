import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Reserve an ephemeral port, then release it — returns a port number that was
/// free a moment ago. Good enough for tests (negligible reuse race).
Future<int> freePort() async {
  final s = await ServerSocket.bind('localhost', 0);
  final port = s.port;
  await s.close();
  return port;
}

/// A loopback IPv4 connection to [port], destroyed when the test ends.
Future<Socket> connectLoopback(int port) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  addTearDown(socket.destroy);
  return socket;
}

/// Expects nothing to be listening on loopback IPv4 [port].
Future<void> expectRefused(int port) => expectLater(
  Socket.connect(InternetAddress.loopbackIPv4, port),
  throwsA(isA<SocketException>()),
);

/// Another process taking loopback IPv4 [port]: it accepts and hangs up.
Future<void> squat(int port) async {
  final squatter = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
  addTearDown(squatter.close);
  squatter.listen((s) => s.destroy());
}
