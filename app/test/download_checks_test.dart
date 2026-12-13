// What a download saves is the audio asked for, or it is not kept: a
// network's sign-in page or a proxy's error sent as though it were the
// file, or a file cut short, is fetched again rather than saved as a
// download that cannot play.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/server_api.dart';

const _job = DownloadJob(
  trackId: 'track',
  renditionId: 'rendition',
  codec: 'flac',
);

void main() {
  group('what is not audio', () {
    List<int> starting(String text) => [...latin1.encode(text), 0, 0, 0];

    test('is not said of audio in any format', () {
      for (final head in [
        starting('fLaC'),
        starting('ID3'),
        [0xFF, 0xFB, 0x90, 0x64],
        starting('OggS'),
        starting('RIFF'),
        [0x00, 0x00, 0x00, 0x20, ...latin1.encode('ftypM4A ')],
        [0x1A, 0x45, 0xDF, 0xA3],
      ]) {
        expect(notAudio(head, size: 1000), isNull, reason: '$head');
      }
    });

    test('is said of a web page, or a document', () {
      for (final text in [
        '<!DOCTYPE html><html>',
        '\r\n  <html><head>',
        '﻿<?xml version="1.0"?>',
        '{"error":{"code":"not_found"}}',
        '[]',
      ]) {
        expect(
          notAudio(utf8.encode(text), size: 1000),
          isA<ServerUnreachableException>(),
          reason: text,
        );
      }
    });

    test('is said of nothing, or of less than the server said', () {
      expect(notAudio(const [], size: 0), isNotNull);
      expect(notAudio(starting('fLaC'), size: 900, expected: 1000), isNotNull);
      expect(notAudio(starting('fLaC'), size: 1000, expected: 1000), isNull);
    });
  });

  group('a download over the app\'s own connection', () {
    late MemoryOfflineStore store;

    HttpTransport transport(List<int> body, {String type = 'audio/flac'}) {
      final client = MockClient(
        (request) async =>
            http.Response.bytes(body, 200, headers: {'content-type': type}),
      );
      final api = ServerApi(
        baseUrl: Uri.parse('http://server.test:4650'),
        client: client,
        token: 'token',
      );
      return HttpTransport(
        api: () => api,
        client: () => client,
        store: () => store,
      );
    }

    setUp(() => store = MemoryOfflineStore());

    Future<Uri> fetch(HttpTransport transport) =>
        transport.fetch(_job, onProgress: (_) {}, isCanceled: () => false);

    test('is saved when it is the audio', () async {
      await fetch(
        transport([...latin1.encode('fLaC'), ...List.filled(500, 1)]),
      );

      expect((await store.savedTracks()).keys, ['track']);
    });

    test('is not saved when a page comes in its place, and starts again '
        'from nothing', () async {
      final page = utf8.encode('<!DOCTYPE html><html>Sign in to the Wi-Fi');

      await expectLater(
        fetch(transport(page)),
        throwsA(isA<ServerUnreachableException>()),
      );

      expect(await store.savedTracks(), isEmpty);
      expect(await store.partSize('track', 'rendition'), 0);
    });

    test('is not saved when nothing came', () async {
      await expectLater(
        fetch(transport(const [])),
        throwsA(isA<ServerUnreachableException>()),
      );

      expect(await store.savedTracks(), isEmpty);
    });
  });
}
