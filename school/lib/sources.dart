import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'ai.dart' show isoDate;
import 'store.dart';

/// Приложение, уведомления которого собираем (Viber, Telegram, журнал).
class AppSource {
  final String package;
  final String label;

  /// Слова через запятую: брать только чаты, в названии которых есть одно из
  /// них. Пусто = все чаты.
  final String chats;

  /// Убирать уведомление с телефона, как только сообщение собрано.
  final bool hide;
  const AppSource(
    this.package,
    this.label, [
    this.chats = '',
    this.hide = false,
  ]);

  bool accepts(String chat) {
    final words = chats
        .toLowerCase()
        .split(',')
        .map((w) => w.trim())
        .where((w) => w.isNotEmpty);
    return words.isEmpty || words.any(chat.toLowerCase().contains);
  }

  Map<String, dynamic> toJson() => {
    'p': package,
    'l': label,
    'c': chats,
    'h': hide,
  };
  factory AppSource.fromJson(Map<String, dynamic> j) => AppSource(
    j['p'] as String,
    j['l'] as String,
    j['c'] as String,
    j['h'] == true,
  );

  static List<AppSource> decode(String? s) => [
    for (final j in jsonDecode(s ?? '[]') as List)
      AppSource.fromJson(j as Map<String, dynamic>),
  ];
}

/// Забирает файлы, которые оставили перехватчик уведомлений и «Поделиться».
/// Каждое сообщение лежит отдельным файлом .json в папке inbox.
Future<int> importInbox(
  Store store,
  Directory dir,
  List<AppSource> sources,
  Directory images,
) async {
  if (!await dir.exists()) return 0;
  final files = [
    await for (final f in dir.list())
      if (f is File && f.path.endsWith('.json')) f,
  ]..sort((a, b) => a.path.compareTo(b.path));
  final byPackage = {for (final s in sources) s.package: s};
  var n = 0;
  for (final f in files) {
    try {
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final name = j['image'] as String? ?? '';
      final picture = File('${dir.path}/$name');
      final has = name.isNotEmpty && await picture.exists();
      final m = messageFromInbox(
        j,
        byPackage,
        has ? '${images.path}/$name' : '',
      );
      if (has && m != null) {
        await images.create(recursive: true);
        await picture.copy(m.image);
      }
      final added = m != null && await store.addMessage(m);
      if (added) n++;
      if (has) {
        await picture.delete();
        if (m != null && !added) await File(m.image).delete();
      }
    } on FormatException {
      // Испорченный файл просто удаляем.
    }
    await f.delete();
  }
  return n;
}

Message? messageFromInbox(
  Map<String, dynamic> j,
  Map<String, AppSource> sources, [
  String image = '',
]) {
  final pkg = j['source'] as String;
  final text = j['text'] as String;
  final time = DateTime.fromMillisecondsSinceEpoch(j['time'] as int);
  if (pkg == 'share') {
    return Message(
      source: 'share',
      label: 'Поделились',
      text: text,
      time: time,
      key: 'share|${time.millisecondsSinceEpoch}|$text|$image',
      image: image,
    );
  }
  final chat = j['chat'] as String;
  final src = sources[pkg];
  if (src == null || !src.accepts(chat)) return null;
  // У точного времени сообщения повтор виден сразу. Если есть только время
  // уведомления, одинаковый текст за день считаем повтором.
  final stamp = j['exact'] == true
      ? '${time.millisecondsSinceEpoch}'
      : isoDate(time);
  final sender = j['sender'] as String;
  return Message(
    source: pkg,
    label: src.label,
    chat: chat,
    sender: sender == chat ? '' : sender,
    text: text,
    time: time,
    key: '$pkg|$chat|$sender|$stamp|$text',
    image: image,
  );
}

/// Свой Telegram-бот: добавляется в чат или получает пересланные сообщения.
class TelegramBot {
  final String token;
  final http.Client client;
  TelegramBot(this.token, [http.Client? client])
    : client = client ?? http.Client();

  Future<dynamic> _call(String method, [Map<String, String>? q]) async {
    // Токен входит в адрес, поэтому текст сетевой ошибки наружу не отдаём.
    try {
      final r = await client
          .get(Uri.https('api.telegram.org', '/bot$token/$method', q))
          .timeout(const Duration(seconds: 30));
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      if (j['ok'] == true) return j['result'];
      throw SourceException(
        r.statusCode == 401 || r.statusCode == 404
            ? 'Telegram не принял токен бота'
            : 'Telegram: ${j['description']}',
      );
    } on SourceException {
      rethrow;
    } catch (_) {
      throw SourceException('Нет связи с Telegram');
    }
  }

  Future<String> username() async => (await _call('getMe'))['username'];

  Future<String> _photo(String fileId, Directory images) async {
    final f = await _call('getFile', {'file_id': fileId});
    try {
      final r = await client
          .get(
            Uri.https('api.telegram.org', '/file/bot$token/${f['file_path']}'),
          )
          .timeout(const Duration(seconds: 60));
      if (r.statusCode != 200) return '';
      await images.create(recursive: true);
      final file = File('${images.path}/tg-${f['file_unique_id']}.jpg');
      await file.writeAsBytes(r.bodyBytes);
      return file.path;
    } catch (_) {
      throw SourceException('Не удалось скачать фото из Telegram');
    }
  }

  Future<int> fetch(Store store, Directory images) async {
    var n = 0;
    while (true) {
      final offset = await store.get('tg_offset') ?? '0';
      final updates =
          await _call('getUpdates', {'offset': offset, 'limit': '100'}) as List;
      for (final u in updates) {
        final photo = telegramPhoto(u as Map<String, dynamic>);
        final m = messageFromTelegram(
          u,
          photo == null ? '' : await _photo(photo, images),
        );
        if (m != null && await store.addMessage(m)) n++;
        await store.set('tg_offset', '${(u['update_id'] as int) + 1}');
      }
      if (updates.length < 100) return n;
    }
  }
}

class SourceException implements Exception {
  final String message;
  SourceException(this.message);
  @override
  String toString() => message;
}

/// Самый крупный вариант фото или картинка, отправленная файлом.
String? telegramPhoto(Map<String, dynamic> u) {
  final m = (u['message'] ?? u['channel_post']) as Map?;
  final doc = m?['document'] as Map?;
  final sizes = m?['photo'] as List? ?? const [];
  if (sizes.isNotEmpty) return sizes.last['file_id'] as String;
  final small = (doc?['file_size'] as int? ?? 0) < 5 << 20;
  return '${doc?['mime_type']}'.startsWith('image/') && small
      ? doc!['file_id'] as String
      : null;
}

Message? messageFromTelegram(Map<String, dynamic> u, [String image = '']) {
  final m = (u['message'] ?? u['channel_post']) as Map<String, dynamic>?;
  final text = (m?['text'] ?? m?['caption'] ?? '') as String;
  if (m == null || text.startsWith('/')) return null;
  final photo = telegramPhoto(u) != null;
  if (text.isEmpty && !photo) return null;
  String person(Map? p) =>
      [p?['first_name'], p?['last_name']].whereType<String>().join(' ');
  final chat = m['chat'] as Map;
  final fwd = m['forward_origin'] as Map?;
  final fwdChat = (fwd?['sender_chat'] ?? fwd?['chat']) as Map?;
  final date = (fwd?['date'] ?? m['date']) as int;
  return Message(
    source: 'telegram_bot',
    label: 'Telegram-бот',
    chat: '${fwdChat?['title'] ?? chat['title'] ?? ''}',
    sender: fwd == null
        ? person(m['from'] as Map?)
        : '${fwd['sender_user_name'] ?? person(fwd['sender_user'] as Map?)}',
    text: photo && image.isEmpty ? '$text (фото не скачалось)'.trim() : text,
    time: DateTime.fromMillisecondsSinceEpoch(date * 1000),
    key: 'tg|${chat['id']}|${m['message_id']}',
    image: image,
  );
}
