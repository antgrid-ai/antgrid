import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/launcher/host_control_client.dart';
import 'package:antgrid/models/session_attention.dart';
import 'package:antgrid/services/control_plane_client.dart';

void main() {
  group('SessionAttention parsing', () {
    test('an advert project carries sessionAttention', () {
      final p = AdvertisedProject.fromJson({
        'projectId': 'p',
        'running': true,
        'sessionAttention': {
          's1': {'message': 'Which file?', 'since': 1234},
          's2': {'since': 99},
        },
      })!;
      expect(p.sessionAttention, {
        's1': const SessionAttention(message: 'Which file?', since: 1234),
        's2': const SessionAttention(since: 99),
      });
    });

    test('absent stays null and garbage entries are dropped', () {
      expect(
        AdvertisedProject.fromJson({'projectId': 'p', 'running': true})!
            .sessionAttention,
        isNull,
      );
      final p = AdvertisedProject.fromJson({
        'projectId': 'p',
        'running': true,
        'sessionAttention': {
          'ok': {'since': 1},
          'bad': 'nope',
          'noSince': {'message': 'x'},
        },
      })!;
      expect(p.sessionAttention, {'ok': const SessionAttention(since: 1)});
      expect(parseSessionAttention('garbage'), isNull);
      expect(SessionAttention.fromJson(42), isNull);
    });
  });

  test('loopback project:list carries sessionAttention and lastActiveAt', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'id': body['id'],
          'ok': true,
          'type': 'project:list',
          'projects': [
            {
              'projectId': 'a',
              'path': '/a',
              'running': true,
              'mode': 'local',
              'lastActiveAt': '2026-12-09T10:00:00.000Z',
              'sessionAttention': {
                's1': {'message': 'ok?', 'since': 7},
              },
            },
            {'projectId': 'b', 'path': '/b', 'running': false, 'mode': 'local'},
          ],
        }),
      );
      await req.response.close();
    });
    final client = HostControlClient(port: server.port, token: 't');
    addTearDown(client.close);
    final list = await client.projectList();
    expect(list[0].lastActiveAt, '2026-12-09T10:00:00.000Z');
    expect(list[0].sessionAttention, {
      's1': const SessionAttention(message: 'ok?', since: 7),
    });
    expect(list[1].sessionAttention, isNull);
    expect(list[1].lastActiveAt, isNull);
  });

  group('Orchestrator summary parsing', () {
    const wire = {
      'open': true,
      'status': 'running',
      'tasks': 2,
      'unfinished': 1,
      'needsYou': 0,
      'needsYouItems': <Object>[],
    };

    test('an advert project carries orchestrator and tolerates its absence', () {
      final p = AdvertisedProject.fromJson({
        'projectId': 'p',
        'running': true,
        'lead': wire,
      })!;
      expect(p.lead?.tasks, 2);
      expect(
        AdvertisedProject.fromJson({'projectId': 'p', 'running': true})!.lead,
        isNull,
      );
    });

    test('projectList parses the orchestrator summary and tolerates its absence',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'id': body['id'],
            'ok': true,
            'type': 'project:list',
            'projects': [
              {
                'projectId': 'a',
                'path': '/a',
                'running': true,
                'mode': 'local',
                'lead': wire,
              },
              {'projectId': 'b', 'path': '/b', 'running': false, 'mode': 'local'},
            ],
          }),
        );
        await req.response.close();
      });
      final client = HostControlClient(port: server.port, token: 't');
      addTearDown(client.close);
      final list = await client.projectList();
      expect(list[0].lead?.open, isTrue);
      expect(list[1].lead, isNull);
    });
  });
}
