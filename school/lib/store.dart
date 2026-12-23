import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Сообщение из любого источника, как оно пришло.
class Message {
  final int id;
  final String source; // пакет приложения, 'telegram_bot', 'share' или 'manual'
  final String label; // название источника для показа
  final String chat;
  final String sender;
  final String text;
  final DateTime time;

  /// Файл картинки или пусто.
  final String image;

  /// Картинку ещё не читала нейросеть.
  final bool unread;

  /// Ключ, по которому отсеиваются повторы.
  final String key;

  const Message({
    this.id = 0,
    required this.source,
    required this.label,
    this.chat = '',
    this.sender = '',
    required this.text,
    required this.time,
    this.image = '',
    this.unread = false,
    required this.key,
  });

  factory Message.fromRow(Map<String, Object?> r) => Message(
    id: r['id'] as int,
    source: r['source'] as String,
    label: r['label'] as String,
    chat: r['chat'] as String,
    sender: r['sender'] as String,
    text: r['text'] as String,
    time: DateTime.fromMillisecondsSinceEpoch(r['time'] as int),
    key: r['ukey'] as String,
    image: r['image'] as String,
    unread: r['unread'] == 1,
  );
}

/// Правило, которое пользователь пишет своими словами.
class Filter {
  final int id;
  final String name;
  final String prompt;
  final bool enabled;

  /// id последнего сообщения, которое нейросеть уже проверила по этому правилу.
  final int cursor;

  const Filter({
    required this.id,
    required this.name,
    required this.prompt,
    this.enabled = true,
    this.cursor = 0,
  });

  factory Filter.fromRow(Map<String, Object?> r) => Filter(
    id: r['id'] as int,
    name: r['name'] as String,
    prompt: r['prompt'] as String,
    enabled: r['enabled'] == 1,
    cursor: r['cursor'] as int,
  );
}

/// То, что нейросеть нашла в сообщении.
class Finding {
  final int id;
  final int filterId;
  final int messageId;
  final String title;
  final String details;
  final String due; // ГГГГ-ММ-ДД или пусто
  final bool done;

  const Finding({
    this.id = 0,
    required this.filterId,
    required this.messageId,
    required this.title,
    this.details = '',
    this.due = '',
    this.done = false,
  });

  factory Finding.fromRow(Map<String, Object?> r) => Finding(
    id: r['id'] as int,
    filterId: r['filter_id'] as int,
    messageId: r['message_id'] as int,
    title: r['title'] as String,
    details: r['details'] as String,
    due: r['due'] as String,
    done: r['done'] == 1,
  );
}

class Store {
  final Database db;
  Store(this.db);

  static Future<Store> open([DatabaseFactory? factory, String? path]) async {
    final f = factory ?? databaseFactory;
    final file = path ?? p.join(await f.getDatabasesPath(), 'svodka.db');
    final db = await f.openDatabase(
      file,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, _) async {
          await _create(db);
          await _addImages(db);
        },
        onUpgrade: (db, _, _) => _addImages(db),
      ),
    );
    return Store(db);
  }

  static Future<void> _addImages(Database db) async {
    await db.execute(
      "ALTER TABLE messages ADD COLUMN image TEXT NOT NULL DEFAULT ''",
    );
    await db.execute(
      'ALTER TABLE messages ADD COLUMN unread INTEGER NOT NULL DEFAULT 0',
    );
  }

  static Future<void> _create(Database db) async {
    await db.execute(
      '''
      CREATE TABLE messages(
        id INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT NOT NULL,
        label TEXT NOT NULL, chat TEXT NOT NULL, sender TEXT NOT NULL,
        text TEXT NOT NULL, time INTEGER NOT NULL, ukey TEXT NOT NULL UNIQUE)''',
    );
    await db.execute('''
      CREATE TABLE filters(
        id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
        prompt TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1,
        cursor INTEGER NOT NULL DEFAULT 0)''');
    await db.execute('''
      CREATE TABLE findings(
        id INTEGER PRIMARY KEY AUTOINCREMENT, filter_id INTEGER NOT NULL,
        message_id INTEGER NOT NULL, title TEXT NOT NULL, details TEXT NOT NULL,
        due TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0,
        UNIQUE(filter_id, message_id, title))''');
    await db.execute('CREATE TABLE kv(k TEXT PRIMARY KEY, v TEXT NOT NULL)');
  }

  // ---- настройки ----
  Future<String?> get(String k) async {
    final r = await db.query('kv', where: 'k=?', whereArgs: [k]);
    return r.isEmpty ? null : r.first['v'] as String;
  }

  Future<void> set(String k, String v) => db.insert('kv', {
    'k': k,
    'v': v,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  // ---- сообщения ----
  /// Возвращает true, если сообщение новое.
  Future<bool> addMessage(Message m) async {
    if (m.text.trim().isEmpty && m.image.isEmpty) return false;
    final before = await db.query(
      'messages',
      columns: ['id'],
      where: 'ukey=?',
      whereArgs: [m.key],
    );
    if (before.isNotEmpty) return false;
    await db.insert('messages', {
      'source': m.source,
      'label': m.label,
      'chat': m.chat,
      'sender': m.sender,
      'text': m.text.trim(),
      'time': m.time.millisecondsSinceEpoch,
      'ukey': m.key,
      'image': m.image,
      'unread': m.image.isEmpty ? 0 : 1,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    return true;
  }

  Future<List<Message>> unreadImages() async => [
    for (final r in await db.query(
      'messages',
      where: 'unread=1',
      orderBy: 'id',
    ))
      Message.fromRow(r),
  ];

  Future<void> setImageText(int id, String text) => db.update(
    'messages',
    {'text': text, 'unread': 0},
    where: 'id=? AND unread=1',
    whereArgs: [id],
  );

  /// Картинка будет прочитана заново, а правила проверят её ещё раз.
  Future<void> rereadImage(int id) => db.transaction((t) async {
    await t.update('messages', {'unread': 1}, where: 'id=?', whereArgs: [id]);
    await t.rawUpdate('UPDATE filters SET cursor=? WHERE cursor>=?', [
      id - 1,
      id,
    ]);
  });

  Future<List<Message>> messages({int limit = 500}) async => [
    for (final r in await db.query(
      'messages',
      orderBy: 'time DESC, id DESC',
      limit: limit,
    ))
      Message.fromRow(r),
  ];

  Future<Message?> message(int id) async {
    final r = await db.query('messages', where: 'id=?', whereArgs: [id]);
    return r.isEmpty ? null : Message.fromRow(r.first);
  }

  Future<List<Message>> messagesAfter(int cursor, int limit) async => [
    for (final r in await db.query(
      'messages',
      where: 'id>?',
      whereArgs: [cursor],
      orderBy: 'id',
      limit: limit,
    ))
      Message.fromRow(r),
  ];

  Future<void> deleteMessage(int id) => db.transaction((t) async {
    await t.delete('findings', where: 'message_id=?', whereArgs: [id]);
    await t.delete('messages', where: 'id=?', whereArgs: [id]);
  });

  // ---- правила ----
  Future<List<Filter>> filters() async => [
    for (final r in await db.query('filters', orderBy: 'id')) Filter.fromRow(r),
  ];

  /// Новое правило по умолчанию проверяет и уже собранные сообщения.
  Future<int> addFilter(String name, String prompt) =>
      db.insert('filters', {'name': name, 'prompt': prompt});

  /// Если текст правила изменился, старые невыполненные находки убираются
  /// и сообщения проверяются заново.
  Future<void> editFilter(Filter f, String name, String prompt) =>
      db.transaction((t) async {
        final changed = prompt != f.prompt;
        if (changed) {
          await t.delete(
            'findings',
            where: 'filter_id=? AND done=0',
            whereArgs: [f.id],
          );
        }
        await t.update(
          'filters',
          {'name': name, 'prompt': prompt, if (changed) 'cursor': 0},
          where: 'id=?',
          whereArgs: [f.id],
        );
      });

  Future<void> enableFilter(int id, bool on) => db.update(
    'filters',
    {'enabled': on ? 1 : 0},
    where: 'id=?',
    whereArgs: [id],
  );

  Future<void> deleteFilter(int id) => db.transaction((t) async {
    await t.delete('findings', where: 'filter_id=?', whereArgs: [id]);
    await t.delete('filters', where: 'id=?', whereArgs: [id]);
  });

  // ---- находки ----
  Future<List<Finding>> findings() async => [
    for (final r in await db.query(
      'findings',
      orderBy: "done, due='', due, id DESC",
    ))
      Finding.fromRow(r),
  ];

  Future<void> setDone(int id, bool done) => db.update(
    'findings',
    {'done': done ? 1 : 0},
    where: 'id=?',
    whereArgs: [id],
  );

  /// Последние находки: нейросеть получает их, чтобы не повторяться.
  Future<List<Finding>> recentFindings(List<Filter> filters) async => [
    for (final r in await db.query(
      'findings',
      where: 'filter_id IN (${filters.map((f) => f.id).join(',')})',
      orderBy: 'id DESC',
      limit: 60,
    ))
      Finding.fromRow(r),
  ];

  /// Сохраняет ответ нейросети и двигает курсоры одним шагом. Правила, которые
  /// за время запроса изменили или уже проверили из фона, пропускаются.
  Future<int> commit(List<Filter> used, int newCursor, List<Finding> found) =>
      db.transaction((t) async {
        var n = 0;
        for (final f in used) {
          final ok = await t.update(
            'filters',
            {'cursor': newCursor},
            where: 'id=? AND cursor=? AND prompt=?',
            whereArgs: [f.id, f.cursor, f.prompt],
          );
          if (ok == 0) continue;
          for (final x in found.where((x) => x.filterId == f.id)) {
            final id = await t.insert('findings', {
              'filter_id': x.filterId,
              'message_id': x.messageId,
              'title': x.title,
              'details': x.details,
              'due': x.due,
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
            if (id > 0) n++;
          }
        }
        return n;
      });
}
