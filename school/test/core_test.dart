import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:svodka/ai.dart';
import 'package:svodka/engine.dart';
import 'package:svodka/sources.dart';
import 'package:svodka/store.dart';

Message msg(String text, {String key = ''}) => Message(
  source: 'x',
  label: 'Viber',
  text: text,
  time: DateTime(2026, 12, 21, 10),
  key: key.isEmpty ? text : key,
);

http.Response js(Object o, [int code = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(o)), code);

Map item(int f, int m, String t, [String due = '']) => {
  'filter': f,
  'message': m,
  'title': t,
  'details': '',
  'due': due,
};

http.Response gemini(List items) => js({
  'candidates': [
    {
      'finishReason': 'STOP',
      'content': {
        'parts': [
          {
            'text': jsonEncode({'items': items}),
          },
        ],
      },
    },
  ],
});

const geminiCfg = AiConfig(kind: AiKind.gemini, key: 'K', model: 'gemini-x');

void main() {
  sqfliteFfiInit();
  late Store s;
  setUp(
    () async =>
        s = await Store.open(databaseFactoryFfiNoIsolate, inMemoryDatabasePath),
  );
  tearDown(() => s.db.close());

  test(
    'Gemini: находка сохраняется, повторно сообщение не отправляется',
    () async {
      await s.addMessage(msg('Математика стр. 5 на завтра'));
      final f = await s.addFilter('Домашка', 'домашние задания');
      final sent = <http.Request>[];
      final ai = Ai(
        geminiCfg,
        MockClient((r) async {
          sent.add(r);
          return gemini([item(f, 1, 'Математика', '2026-12-22')]);
        }),
      );
      expect(await runFilters(s, ai), 1);
      expect(await runFilters(s, ai), 0);
      expect(sent.length, 1);
      expect(sent.first.url.path, '/v1beta/models/gemini-x:generateContent');
      expect(sent.first.headers['x-goog-api-key'], 'K');
      expect(sent.first.url.query, isEmpty);
      expect(sent.first.body, contains('домашние задания'));
      expect((await s.findings()).single.due, '2026-12-22');
    },
  );

  test('ошибка нейросети не теряет сообщения', () async {
    await s.addMessage(msg('a'));
    final f = await s.addFilter('n', 'p');
    final bad = Ai(
      geminiCfg,
      MockClient(
        (_) async => js({
          'error': {'message': 'quota'},
        }, 429),
      ),
    );
    await expectLater(runFilters(s, bad), throwsA(isA<AiException>()));
    expect((await s.filters()).single.cursor, 0);
    final good = Ai(
      geminiCfg,
      MockClient((_) async => gemini([item(f, 1, 't')])),
    );
    expect(await runFilters(s, good), 1);
  });

  test(
    'новое правило проверяет старые сообщения, большие объёмы идут частями',
    () async {
      for (var i = 0; i < 65; i++) {
        await s.addMessage(msg('m$i'));
      }
      var calls = 0;
      final ai = Ai(
        geminiCfg,
        MockClient((_) async {
          calls++;
          return gemini([]);
        }),
      );
      await s.addFilter('a', 'a');
      await s.addFilter('b', 'b');
      await runFilters(s, ai);
      expect(calls, 3); // оба правила в одном запросе
      await s.addFilter('c', 'c');
      await runFilters(s, ai);
      expect(calls, 6);
    },
  );

  test(
    'правило изменили во время запроса: старый ответ отбрасывается',
    () async {
      await s.addMessage(msg('a'));
      await s.addFilter('n', 'old');
      final f = (await s.filters()).single;
      await s.editFilter(f, 'n', 'new');
      final n = await s.commit(
        [f],
        1,
        [Finding(filterId: f.id, messageId: 1, title: 't')],
      );
      expect(n, 0);
      expect((await s.filters()).single.cursor, 0);
    },
  );

  test('Claude: формат запроса и отказ', () async {
    late http.Request req;
    var stop = 'end_turn';
    Ai ai(String model) => Ai(
      AiConfig(kind: AiKind.claude, key: 'K', model: model),
      MockClient((r) async {
        req = r;
        return js({
          'stop_reason': stop,
          'content': [
            {'type': 'thinking', 'thinking': ''},
            {'type': 'text', 'text': '{"items":[]}'},
          ],
        });
      }),
    );
    final f = [const Filter(id: 1, name: 'n', prompt: 'p')];
    await ai('claude-opus-5-6').analyze(f, [], DateTime(2026));
    expect(req.headers['x-api-key'], 'K');
    expect(jsonDecode(req.body)['fallbacks'], 'default');
    await ai('claude-haiku-5-5').analyze(f, [], DateTime(2026));
    expect(jsonDecode(req.body).containsKey('fallbacks'), false);
    stop = 'refusal';
    await expectLater(
      ai('claude-opus-5-6').analyze(f, [], DateTime(2026)),
      throwsA(isA<AiException>()),
    );
  });

  test(
    'совместимый сервис: свой адрес, JSON внутри текста, только https',
    () async {
      late http.Request req;
      final client = MockClient((r) async {
        req = r;
        return js({
          'choices': [
            {
              'finish_reason': 'stop',
              'message': {
                'content': 'Вот:\n```json\n{"items":[{"filter":"1","message":7,"title":"T","due":"2026-02-31"}]}\n```',
              },
            },
          ],
        });
      });
      Ai ai(String u) => Ai(
        AiConfig(kind: AiKind.custom, key: 'K', model: 'm', customUrl: u),
        client,
      );
      final f = [const Filter(id: 1, name: 'n', prompt: 'p')];
      final m = [
        Message(
          id: 7,
          source: '',
          label: '',
          text: 't',
          time: DateTime(2026),
          key: '',
        ),
      ];
      final r = await ai('https://ai.example/v1/')
          .analyze(f, m, DateTime(2026));
      expect(req.url.toString(), 'https://ai.example/v1/chat/completions');
      expect(r.single.title, 'T');
      expect(r.single.due, ''); // 31 февраля не бывает
      await expectLater(
        ai('http://ai.example').models(),
        throwsA(isA<AiException>()),
      );
    },
  );

  test('чужие номера и мусор в ответе отбрасываются', () {
    final f = [const Filter(id: 1, name: 'n', prompt: 'p')];
    expect(
      parseFindings(
        '{"items":[{"filter":9,"message":9,"title":"x"},5]}',
        f,
        [],
      ),
      isEmpty,
    );
    expect(() => parseFindings('не знаю', f, []), throwsA(isA<AiException>()));
  });

  test('модели Gemini: только текстовые, предлагается flash', () async {
    final ai = Ai(
      geminiCfg,
      MockClient(
        (_) async => js({
          'models': [
            {
              'name': 'models/embed',
              'supportedGenerationMethods': ['embedContent'],
            },
            {
              'name': 'models/gemini-3-pro',
              'supportedGenerationMethods': ['generateContent'],
            },
            {
              'name': 'models/gemini-3-flash',
              'supportedGenerationMethods': ['generateContent'],
            },
          ],
        }),
      ),
    );
    final m = await ai.models();
    expect(m, ['gemini-3-pro', 'gemini-3-flash']);
    expect(Ai.suggest(AiKind.gemini, m), 'gemini-3-flash');
  });

  test('уведомления: выбранные чаты, без повторов, файлы убираются', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    var i = 0;
    void put(
      String src,
      String chat,
      String text, {
      int time = 1000,
      bool exact = true,
    }) => File('${dir.path}/${i++}.json').writeAsStringSync(
      jsonEncode({
        'source': src,
        'chat': chat,
        'sender': 'Анна',
        'text': text,
        'time': time,
        'exact': exact,
      }),
    );
    put('viber', '7Б родители', 'Собрание');
    put('viber', '7Б родители', 'Собрание');
    put('viber', 'Мама', 'Личное');
    put('bank', '7Б', 'Чужое');
    put('viber', '7Б', 'одно', time: 1000, exact: false);
    put('viber', '7Б', 'одно', time: 60000, exact: false);
    put('share', '', 'Поделились');
    File('${dir.path}/z.json').writeAsStringSync('{');
    final n = await importInbox(s, dir, const [
      AppSource('viber', 'Viber', '7б, школа'),
    ]);
    expect(n, 3);
    expect((await s.messages()).map((m) => m.text).toSet(), {
      'Собрание',
      'одно',
      'Поделились',
    });
    expect(dir.listSync(), isEmpty);
  });

  test(
    'Telegram: пересланное, команды, сдвиг, токен не попадает в ошибку',
    () async {
      final offsets = <String?>[];
      final bot = TelegramBot(
        'SECRET',
        MockClient((r) async {
          offsets.add(r.url.queryParameters['offset']);
          return js({
            'ok': true,
            'result': offsets.length > 1
                ? []
                : [
                    {
                      'update_id': 5,
                      'message': {
                        'message_id': 1,
                        'date': 100,
                        'chat': {'id': 1},
                        'text': '/start',
                      },
                    },
                    {
                      'update_id': 6,
                      'message': {
                        'message_id': 2,
                        'date': 100,
                        'chat': {'id': 1},
                        'text': 'Экскурсия',
                        'forward_origin': {
                          'type': 'user',
                          'date': 50,
                          'sender_user': {'first_name': 'Ольга'},
                        },
                      },
                    },
                  ],
          });
        }),
      );
      expect(await bot.fetch(s), 1);
      final m = (await s.messages()).single;
      expect([m.sender, m.time.millisecondsSinceEpoch], ['Ольга', 50000]);
      await bot.fetch(s);
      expect(offsets, ['0', '7']);
      final broken = TelegramBot(
        'SECRET',
        MockClient((r) async => throw http.ClientException('x', r.url)),
      );
      await expectLater(
        broken.username(),
        throwsA(predicate((e) => !'$e'.contains('SECRET'))),
      );
    },
  );

  test('виджет: только невыполненное, с датой', () {
    final j = jsonDecode(
      widgetPayload(
        [const Filter(id: 1, name: 'Д', prompt: 'p')],
        [
          const Finding(
            filterId: 1,
            messageId: 1,
            title: 'A',
            due: '2026-12-24',
          ),
          const Finding(filterId: 1, messageId: 1, title: 'B', done: true),
        ],
      ),
    );
    expect(j[0]['lines'], ['24.12  A']);
  });
}
