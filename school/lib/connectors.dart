import 'dart:convert';

import 'package:http/http.dart' as http;

import 'ai.dart' show AiException, isoDate;
import 'sources.dart' show SourceException;
import 'store.dart';

/// Способ, которым можно связать платформу с приложением.
enum Method {
  api('Прямое подключение'),
  web('Чтение сайта после входа'),
  notifications('Уведомления телефона'),
  telegramBot('Telegram-бот'),
  manual('Вручную: «Поделиться» или вставка');

  final String title;
  const Method(this.title);
}

class ConnectorField {
  final String id, title, help;
  const ConnectorField(this.id, this.title, this.help);
}

/// Один из вариантов, предложенных нейросетью.
class ConnectorOption {
  final Method method;
  final String explain;
  final List<String> steps;
  final String url; // для web
  final List<ConnectorField> fields; // для api
  final List<Map<String, dynamic>> requests; // для api
  const ConnectorOption({
    required this.method,
    this.explain = '',
    this.steps = const [],
    this.url = '',
    this.fields = const [],
    this.requests = const [],
  });

  /// Сайты, которым уйдут введённые ключи. Показываются до ввода.
  Set<String> get hosts => {
    for (final r in requests) Uri.parse(r['url'] as String).host,
  };

  Map<String, dynamic> toJson() => {
    'method': method == Method.telegramBot ? 'telegram_bot' : method.name,
    'explain': explain,
    'steps': steps,
    'url': url,
    'fields': [
      for (final f in fields) {'id': f.id, 'title': f.title, 'help': f.help},
    ],
    'requests': requests,
  };

  /// Возвращает null, если вариант составлен неверно или небезопасно.
  static ConnectorOption? parse(Object? j) {
    if (j is! Map) return null;
    final method = switch (j['method']) {
      'api' => Method.api,
      'web' => Method.web,
      'notifications' => Method.notifications,
      'telegram_bot' => Method.telegramBot,
      'manual' => Method.manual,
      _ => null,
    };
    if (method == null) return null;
    final url = '${j['url'] ?? ''}';
    if (method == Method.web && !_safeUrl(url)) return null;
    final requests = [
      for (final r in j['requests'] is List ? j['requests'] as List : const [])
        if (r is Map) r.cast<String, dynamic>(),
    ];
    if (method == Method.api &&
        (requests.isEmpty || !requests.every((r) => _safeUrl('${r['url']}')))) {
      return null;
    }
    return ConnectorOption(
      method: method,
      explain: '${j['explain'] ?? ''}',
      steps: [
        for (final s in j['steps'] is List ? j['steps'] as List : const [])
          '$s',
      ],
      url: url,
      requests: requests,
      fields: [
        for (final f in j['fields'] is List ? j['fields'] as List : const [])
          if (f is Map && f['id'] != null)
            ConnectorField(
              '${f['id']}',
              '${f['title'] ?? f['id']}',
              '${f['help'] ?? ''}',
            ),
      ],
    );
  }

  /// Только https, и адрес сайта не может зависеть от подстановок.
  static bool _safeUrl(String s) {
    final m = RegExp(r'^https://([^/?#]+)').firstMatch(s);
    return m != null &&
        RegExp(r'^[A-Za-z0-9.-]+(:\d+)?$').hasMatch(m[1]!) &&
        Uri.tryParse(s) != null;
  }
}

List<ConnectorOption> parseOptions(String raw) {
  final a = raw.indexOf('{'), b = raw.lastIndexOf('}');
  dynamic j;
  try {
    j = jsonDecode(raw.substring(a, b + 1));
  } catch (_) {}
  final list = j is Map ? j['options'] ?? [j] : null;
  final out = [
    for (final o in list is List ? list : const []) ?ConnectorOption.parse(o),
  ];
  if (out.isEmpty) {
    throw AiException('В ответе нет ни одного подходящего способа');
  }
  return out;
}

/// Подключённая платформа (api или web). Ключи хранятся отдельно.
class Connector {
  final String id, name;
  final ConnectorOption option;
  const Connector(this.id, this.name, this.option);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'option': option.toJson(),
  };

  static List<Connector> decode(String? s) => [
    for (final j in jsonDecode(s ?? '[]') as List)
      if (ConnectorOption.parse(j['option']) case final o?)
        Connector(j['id'] as String, j['name'] as String, o),
  ];
}

const _maxText = 20000;

String _cut(String s) => s.length > _maxText ? s.substring(0, _maxText) : s;

/// Страница целиком: новое сообщение появляется, только если текст изменился.
Message pageMessage(Connector c, String text, DateTime now) {
  final t = _cut(text.trim());
  return Message(
    source: 'connector:${c.id}',
    label: c.name,
    text: t,
    time: now,
    key: 'page|${c.id}|$t',
  );
}

/// Выполняет запросы подключения и превращает ответы в сообщения.
class ConnectorRunner {
  final Connector connector;
  final Map<String, String> secrets;
  final http.Client client;
  final DateTime now;
  ConnectorRunner(
    this.connector,
    this.secrets, {
    http.Client? client,
    DateTime? now,
  }) : client = client ?? http.Client(),
       now = now ?? DateTime.now();

  late final Map<String, String> _vars = {
    'today': isoDate(now),
    'week_ago': isoDate(DateTime(now.year, now.month, now.day - 7)),
    'week_ahead': isoDate(DateTime(now.year, now.month, now.day + 7)),
    ...secrets,
  };
  // Куки каждого сайта отдельно, чтобы не ушли на чужой.
  final Map<String, Map<String, String>> _cookies = {};

  Future<List<Message>> run() async {
    final out = <Message>[];
    for (final r in connector.option.requests) {
      out.addAll(await _step(r));
    }
    return out;
  }

  String _fill(String s, [String Function(String)? encode]) =>
      s.replaceAllMapped(RegExp(r'\{\{\s*([\w-]+)\s*\}\}'), (m) {
        final v = _vars[m[1]];
        if (v == null) throw SourceException('Нет значения «${m[1]}»');
        return encode == null ? v : encode(v);
      });

  Object? _fillDeep(Object? o) => switch (o) {
    String s => _fill(s),
    List l => [for (final x in l) _fillDeep(x)],
    Map m => {for (final e in m.entries) '${e.key}': _fillDeep(e.value)},
    _ => o,
  };

  Future<List<Message>> _step(Map<String, dynamic> r) async {
    final uri = Uri.parse(_fill('${r['url']}', Uri.encodeComponent));
    final req = http.Request('${r['method'] ?? 'GET'}'.toUpperCase(), uri)
      // Переадресация могла бы увести ключи на другой сайт.
      ..followRedirects = false;
    if (r['headers'] is Map) {
      (r['headers'] as Map).forEach((k, v) => req.headers['$k'] = _fill('$v'));
    }
    final jar = _cookies.putIfAbsent(uri.host, () => {});
    if (jar.isNotEmpty) {
      req.headers['cookie'] = [
        for (final c in jar.entries) '${c.key}=${c.value}',
      ].join('; ');
    }
    if (r['form'] is Map) {
      req.bodyFields = {
        for (final e in (r['form'] as Map).entries)
          '${e.key}': _fill('${e.value}'),
      };
    } else if (r['json'] != null) {
      req.headers.putIfAbsent('content-type', () => 'application/json');
      req.body = jsonEncode(_fillDeep(r['json']));
    }

    final http.Response res;
    try {
      res = await http.Response.fromStream(
        await client.send(req).timeout(const Duration(seconds: 40)),
      );
    } catch (_) {
      throw SourceException('${connector.name}: нет связи с ${uri.host}');
    }
    for (final c in res.headersSplitValues['set-cookie'] ?? const <String>[]) {
      final kv = c.split(';').first, i = kv.indexOf('=');
      if (i > 0) jar[kv.substring(0, i).trim()] = kv.substring(i + 1).trim();
    }
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    // Вход на сайт часто отвечает переадресацией: это не ошибка, если шаг
    // нужен только ради куки.
    final loginOnly = r['collect'] != true;
    if (res.statusCode >= 400 || (res.statusCode >= 300 && !loginOnly)) {
      throw SourceException(
        '${connector.name}: ${uri.host} ответил ${res.statusCode}. '
        '${_scrub(body.length > 300 ? body.substring(0, 300) : body)}',
      );
    }
    dynamic data;
    try {
      data = jsonDecode(body);
    } catch (_) {}
    if (r['save'] is Map) {
      for (final e in (r['save'] as Map).entries) {
        final v = pick(data, '${e.value}');
        if (v == null) {
          throw SourceException(
            '${connector.name}: в ответе нет поля «${e.value}»',
          );
        }
        _vars['${e.key}'] = '$v';
      }
    }
    if (loginOnly) return const [];
    return _messages(r, data, body);
  }

  List<Message> _messages(Map<String, dynamic> r, dynamic data, String body) {
    if (r['items'] == null || data == null) {
      final text = data != null ? jsonEncode(data) : htmlToText(body);
      return [if (text.trim().isNotEmpty) pageMessage(connector, text, now)];
    }
    final items = pick(data, '${r['items']}');
    if (items is! List) {
      throw SourceException(
        '${connector.name}: по пути «${r['items']}» нет списка',
      );
    }
    String field(Object? item, String name) {
      final path = r[name];
      if (path == null) return '';
      // Несколько путей через «|» склеиваются в один текст.
      return [for (final p in '$path'.split('|')) ?pick(item, p.trim())]
          .map((v) => htmlToText('$v'))
          .where((v) => v.isNotEmpty)
          .join('\n');
    }

    return [
      for (final x in items)
        if (field(x, 'text') case final text when text.isNotEmpty)
          Message(
            source: 'connector:${connector.id}',
            label: connector.name,
            chat: field(x, 'chat'),
            sender: field(x, 'sender'),
            text: _cut(text),
            time: parseTime(field(x, 'time')) ?? now,
            key: 'conn|${connector.id}|${field(x, 'key')}|$text',
          ),
    ];
  }

  /// Текст ошибки может уйти нейросети, поэтому ключи из него убираем.
  String _scrub(String s) {
    for (final e in _vars.entries) {
      if (const {'today', 'week_ago', 'week_ahead'}.contains(e.key)) continue;
      if (e.value.isNotEmpty) s = s.replaceAll(e.value, '***');
    }
    return s;
  }
}

/// Значение по пути вида data.items.0.title; пустой путь даёт весь объект.
dynamic pick(dynamic o, String path) {
  if (path.isEmpty) return o;
  for (final k in path.split('.')) {
    if (o is Map) {
      o = o[k];
    } else if (o is List) {
      final i = int.tryParse(k);
      o = i != null && i >= 0 && i < o.length ? o[i] : null;
    } else {
      return null;
    }
  }
  return o;
}

DateTime? parseTime(String s) {
  final n = num.tryParse(s);
  if (n == null) return DateTime.tryParse(s)?.toLocal();
  return DateTime.fromMillisecondsSinceEpoch((n > 1e11 ? n : n * 1000).toInt());
}

String htmlToText(String s) {
  if (!s.contains('<')) return s.trim();
  return s
      .replaceAll(
        RegExp(
          r'<(script|style)\b.*?</\1>',
          dotAll: true,
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '')
      .replaceAll(
        RegExp(
          r'<(br|/p|/div|/li|/tr|/h\d|/item)\b[^>]*>',
          caseSensitive: false,
        ),
        '\n',
      )
      .replaceAll(RegExp(r'<[a-zA-Z/!?][^>]*>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\s*\n\s*'), '\n')
      .trim();
}

/// Инструкция, по которой любая нейросеть готовит подключение.
const connectorPrompt = r'''
Ты помогаешь подключить платформу к приложению «Сводка». Оно собирает сообщения и информацию с разных платформ, а потом отбирает важное по правилам пользователя. Пользователь не программист. Он назовёт платформу, а ты найди все реальные способы получать из неё его собственную информацию и опиши их в формате, который приложение выполнит само.

Если у тебя есть поиск в интернете, проверь по официальной документации, есть ли у платформы API, RSS, экспорт календаря и веб-версия. Не выдумывай адреса и поля. Если не уверен в адресе API, не предлагай способ api.

Приложение умеет пять способов (method):
1. "api": приложение само отправляет запросы. Подходит, если есть открытый API с личным ключом, RSS, ссылка на календарь ICS или другой адрес, который отдаёт данные. Работает в фоне.
2. "web": пользователь один раз входит на сайт во встроенном браузере, дальше приложение открывает нужную страницу и читает с неё текст. Подходит почти любому сайту с личным кабинетом, работает при открытии приложения. Нужен "url" страницы.
3. "notifications": приложение на Android забирает текст из уведомлений другого приложения и может сразу их скрывать. Подходит мессенджерам без API, например Viber. На iPhone не работает.
4. "telegram_bot": свой бот в Telegram, которому пересылают сообщения и фото или которого добавляют в чат.
5. "manual": «Поделиться» текстом или картинкой либо вставка вручную. Предлагай последним, работает всегда.

Ответь только JSON, лучшие способы первыми:
{"options":[{
  "method":"api",
  "explain":"что будет собираться и какие есть ограничения, 1-2 простых предложения",
  "steps":["что пользователю сделать, по шагам, с точными названиями кнопок, если знаешь"],
  "url":"https://... только для web",
  "fields":[{"id":"token","title":"Ключ доступа","help":"где его взять"}],
  "requests":[
    {"method":"POST","url":"https://api.example.com/login","json":{"key":"{{token}}"},"save":{"session":"data.token"}},
    {"method":"GET","url":"https://api.example.com/messages?from={{week_ago}}","headers":{"Authorization":"Bearer {{session}}"},
     "collect":true,"items":"data.messages","text":"title|body","chat":"group.name","sender":"author.name","time":"created_at","key":"id"}
  ]
}]}

Правила для api:
- Запросы идут по порядку. Куки сохраняются между запросами к одному сайту. Переадресации не выполняются.
- "collect":true ставь только запросам, из ответа которых берётся информация. Остальные служат для входа.
- Тело запроса: "json" (объект) или "form" (поля формы).
- "save" запоминает значения из JSON-ответа, дальше они доступны как {{имя}}.
- Пути пишутся через точку, номера в списках числом: data.0.name. "items" указывает на список. Если список и есть весь ответ, напиши "items":"". В "text" можно склеить несколько полей через |.
- Если ответ не JSON (RSS, ICS, HTML) или его удобнее прочитать целиком, не указывай items: нейросеть приложения разберёт текст сама.
- Подстановки: {{today}}, {{week_ago}}, {{week_ahead}} (ГГГГ-ММ-ДД) и id из fields.
- Только https. Адрес сайта пиши полностью, без подстановок в имени сайта.
- Запросы только читают данные. Ничего не отправляй, не меняй и не удаляй в аккаунте пользователя.
- Все ключи и пароли описывай в fields. Никогда не проси прислать их тебе и не вставляй в ответ.
- Не предлагай обход защиты, капчи и чужие неофициальные сервисы, которым нужно отдать пароль.
''';

String connectorRequest(String name, String about) =>
    'Платформа: $name'
    '${about.trim().isEmpty ? '' : '\nЧто известно: ${about.trim()}'}';

String connectorFix(String name, ConnectorOption o, String error) =>
    'Платформа: $name\nЭтот способ не сработал:\n${jsonEncode(o.toJson())}\n'
    'Ошибка: $error\nИсправь его или предложи другие способы. '
    'Ответь в том же формате.';
