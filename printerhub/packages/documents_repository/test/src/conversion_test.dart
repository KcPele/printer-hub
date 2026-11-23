import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:api_client/api_client.dart';
import 'package:api_client/testing.dart';
import 'package:dio/dio.dart';
import 'package:documents_repository/documents_repository.dart';
import 'package:documents_repository/testing.dart';
import 'package:flutter_test/flutter_test.dart';

const _org = 'org-1';
const _conversions = '/api/v1/organizations/$_org/conversions';
const _tick = Duration(milliseconds: 1);

void main() {
  late FakeApi api;
  late FakeFileTransfer storage;
  late Directory directory;
  late DocumentsRepository repository;
  late File source;

  /// The statuses the API reports, one per poll; the last one repeats.
  late List<Map<String, Object?>> polls;
  late FakeResponse Function(RequestOptions request) onCreate;
  var polled = 0;

  Map<String, Object?> detail(String status, {String? error, String? url}) => {
    'id': 'conversion-1',
    'file_name': 'Report.docx',
    'mime_type': 'application/octet-stream',
    'size_bytes': 12,
    'status': status,
    'error_code': error,
    'download_url': url,
    'download_expires_at': null,
    'created_at': '2026-11-23T10:00:00Z',
  };

  setUp(() {
    polled = 0;
    polls = [
      detail('queued'),
      detail('converting'),
      detail('done', url: 'https://storage.example.com/pdf?signature=down'),
    ];
    onCreate = (request) => FakeResponse(201, {
      ...detail('awaiting_upload'),
      'upload': {
        'url': 'https://storage.example.com/docx?signature=up',
        'method': 'PUT',
        'headers': {'Content-Type': 'application/octet-stream'},
        'expires_at': '2026-11-23T10:15:00Z',
      },
    });
    storage = FakeFileTransfer()..stored['/pdf'] = utf8.encode('%PDF-1.7 hi');
    directory = Directory.systemTemp.createTempSync('conversion_test');
    addTearDown(() => directory.deleteSync(recursive: true));
    source = File('${directory.path}/Report.docx')..writeAsStringSync('docx');

    api = FakeApi((request) async {
      if (request.method == 'POST' && request.path == _conversions) {
        return onCreate(request);
      }
      if (request.path.endsWith('/start')) {
        return FakeResponse(200, detail('queued'));
      }
      final index = polled < polls.length ? polled : polls.length - 1;
      polled++;
      return FakeResponse(200, polls[index]);
    });
    final client = PrinterHubClient(
      baseUrl: Uri.parse('https://api.example.com'),
      tokenStore: InMemoryTokenStore(),
      httpClientAdapter: api,
    );
    addTearDown(client.close);
    repository = DocumentsRepository(
      client: client,
      transfer: storage,
      directory: directory,
    );
  });

  Stream<ConversionProgress> convert({String name = 'Report.docx'}) {
    return repository.convertToPdf(
      organizationId: _org,
      file: source,
      name: name,
      mimeType: 'application/octet-stream',
      every: _tick,
    );
  }

  test(
    'sends the file, waits for the workspace, and fetches the PDF',
    () async {
      final progress = await convert().toList();

      expect(progress.map((p) => p.runtimeType), [
        ConversionSending,
        ConversionWorking,
        ConversionDone,
      ]);
      final pdf = (progress.last as ConversionDone).pdf;
      expect(pdf.path, '${directory.path}/conversion-1/Report.pdf');
      expect(utf8.decode(pdf.readAsBytesSync()), '%PDF-1.7 hi');

      final create = api.requests.first;
      expect(create.headers['Idempotency-Key'], hasLength(36));
      expect(jsonDecode(jsonEncode(create.data)), {
        'file_name': 'Report.docx',
        'mime_type': 'application/octet-stream',
        'size_bytes': 4,
      });
      final upload = storage.uploads.single;
      expect(upload.url.queryParameters['signature'], 'up');
      expect(upload.method, 'PUT');
      expect(utf8.decode(storage.stored['/docx']!), 'docx');
      expect(api.requests[1].path, '$_conversions/conversion-1/start');
      // Three polls: queued, converting, done.
      expect(api.requests.where((r) => r.method == 'GET'), hasLength(3));
    },
  );

  test('names the PDF after the file without its ending, or as it is '
      'when it has none', () async {
    final dotted = await convert(name: 'My.report.v2.docx').toList();
    expect(
      (dotted.last as ConversionDone).pdf.path,
      endsWith('/My.report.v2.pdf'),
    );
    polled = 0;
    final bare = await convert(name: 'a/b').toList();
    expect((bare.last as ConversionDone).pdf.path, endsWith('/a-b.pdf'));
  });

  test('says why a conversion failed', () async {
    polls = [detail('failed', error: 'conversion.password_protected')];

    final progress = await convert().toList();

    expect(progress.last, isA<ConversionFailed>());
    expect(
      (progress.last as ConversionFailed).code,
      'conversion.password_protected',
    );
  });

  test('has a code for a failure that came with none', () async {
    polls = [detail('failed')];
    expect(
      ((await convert().toList()).last as ConversionFailed).code,
      'conversion.failed',
    );
  });

  test('fails when it is done but there is no PDF to fetch', () async {
    polls = [detail('done')];
    expect(
      ((await convert().toList()).last as ConversionFailed).code,
      'conversion.failed',
    );
  });

  test('says what the API refused with', () async {
    onCreate = (_) => FakeResponse.problem(403, 'conversion.disabled');

    final progress = await convert().toList();

    expect(progress.map((p) => p.runtimeType), [
      ConversionSending,
      ConversionFailed,
    ]);
    expect((progress.last as ConversionFailed).code, 'conversion.disabled');
    expect(storage.uploads, isEmpty);
  });

  test('says when the API cannot be reached', () async {
    api.handler = (_) => throw const SocketException('offline');

    expect(
      ((await convert().toList()).last as ConversionFailed).code,
      'conversion.unreachable',
    );
  });

  group('while waiting for the workspace', () {
    /// Fails the next [times] polls as if the network dropped.
    void dropPolls(int times) {
      final inner = api.handler;
      var dropped = 0;
      api.handler = (request) async {
        if (request.method == 'GET' && dropped < times) {
          dropped++;
          throw const SocketException('blip');
        }
        return await inner(request);
      };
    }

    test('asks again after a few dropped answers in a row', () async {
      dropPolls(3);

      final progress = await convert().toList();

      expect(progress.last, isA<ConversionDone>());
    });

    test('gives up after a fourth dropped answer in a row', () async {
      dropPolls(4);

      final progress = await convert().toList();

      expect(
        (progress.last as ConversionFailed).code,
        'conversion.unreachable',
      );
      expect(polled, 0);
    });

    test('counts only the dropped answers in a row', () async {
      polls = [
        detail('queued'),
        detail('queued'),
        detail('done', url: 'https://storage.example.com/pdf?signature=down'),
      ];
      final inner = api.handler;
      var asked = 0;
      api.handler = (request) async {
        // Two answers dropped either side of one that arrives.
        if (request.method == 'GET' && {0, 1, 3, 4}.contains(asked++)) {
          throw const SocketException('blip');
        }
        return await inner(request);
      };

      final progress = await convert().toList();

      expect(progress.last, isA<ConversionDone>());
    });
  });

  test('says when the file cannot be sent or fetched', () async {
    storage.broken = true;
    expect(
      ((await convert().toList()).last as ConversionFailed).code,
      'conversion.transfer',
    );

    storage.broken = false;
    storage.stored.remove('/pdf');
    expect(
      ((await convert().toList()).last as ConversionFailed).code,
      'conversion.transfer',
    );
  });

  test('stops asking when the listener goes away', () async {
    polls = [detail('queued')];
    late StreamSubscription<ConversionProgress> subscription;
    subscription = convert().listen((progress) {
      if (progress is ConversionWorking) unawaited(subscription.cancel());
    });
    await Future<void>.delayed(_tick * 20);
    expect(api.requests.where((r) => r.method == 'GET'), isEmpty);
  });

  test('stops asking when it goes away while the workspace works', () async {
    polls = [detail('queued')];
    final subscription = convert().listen(null);
    int asks() => api.requests.where((r) => r.method == 'GET').length;
    while (asks() < 2) {
      await Future<void>.delayed(_tick);
    }
    await subscription.cancel();
    // A request already on its way may still land; none after it.
    await Future<void>.delayed(_tick * 10);
    final asked = asks();

    await Future<void>.delayed(_tick * 30);

    expect(asks(), asked);
  });

  test('says when the file to send is not there', () async {
    source.deleteSync();

    final progress = await convert().toList();

    expect((progress.last as ConversionFailed).code, 'conversion.transfer');
    expect(api.requests, isEmpty);
  });

  test('does not start the conversion when cancelled while sending', () async {
    late StreamSubscription<ConversionProgress> subscription;
    subscription = convert().listen((progress) {
      if (progress is ConversionSending) unawaited(subscription.cancel());
    });
    await Future<void>.delayed(_tick * 30);

    expect(api.requests.map((r) => r.path), [_conversions]);
    expect(storage.stored.containsKey('/docx'), isTrue);
  });

  test('does not fetch the PDF when cancelled as it is ready', () async {
    late StreamSubscription<ConversionProgress> subscription;
    final inner = api.handler;
    api.handler = (request) async {
      final response = await inner(request);
      if (request.method == 'GET') unawaited(subscription.cancel());
      return response;
    };
    polls = [detail('done', url: 'https://storage.example.com/pdf?s=1')];
    subscription = convert().listen(null);
    await Future<void>.delayed(_tick * 30);

    expect(api.requests.where((r) => r.method == 'GET'), hasLength(1));
    expect(Directory('${directory.path}/conversion-1').existsSync(), isFalse);
  });
}
