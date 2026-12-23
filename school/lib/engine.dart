import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:home_widget/home_widget.dart';
import 'package:path_provider/path_provider.dart';

import 'ai.dart';
import 'connectors.dart';
import 'sources.dart';
import 'store.dart';

const batchSize = 30;

/// Превращает картинки в текст. Делается до правил, чтобы те видели содержимое.
Future<void> readImages(Store store, Ai ai) async {
  for (final m in await store.unreadImages()) {
    final file = File(m.image);
    var text = '(не удалось прочитать изображение)';
    if (await file.exists()) {
      try {
        text = await ai.readImage(await file.readAsBytes());
      } on AiException catch (e) {
        // Из-за одной плохой картинки остальное останавливаться не должно.
        if (!e.permanent) rethrow;
      }
    }
    await store.setImageText(
      m.id,
      m.text.isEmpty ? text : '${m.text}\n\n$text',
    );
  }
}

/// Прогоняет непроверенные сообщения через нейросеть. Возвращает число находок.
Future<int> runFilters(Store store, Ai ai, {DateTime? now}) async {
  await readImages(store, ai);
  var found = 0;
  while (true) {
    final filters = (await store.filters()).where((f) => f.enabled).toList();
    // Правила с одинаковым курсором идут одним запросом: так дешевле.
    final groups = <int, List<Filter>>{};
    for (final f in filters) {
      groups.putIfAbsent(f.cursor, () => []).add(f);
    }
    var worked = false;
    for (final g in groups.entries) {
      final batch = await store.messagesAfter(g.key, batchSize);
      if (batch.isEmpty) continue;
      worked = true;
      final items = await ai.analyze(
        g.value,
        batch,
        now ?? DateTime.now(),
        await store.recentFindings(g.value),
      );
      found += await store.commit(g.value, batch.last.id, items);
    }
    if (!worked) return found;
  }
}

/// Данные для виджетов: по каждому правилу список невыполненного.
String widgetPayload(List<Filter> filters, List<Finding> findings) =>
    jsonEncode([
      for (final f in filters)
        {
          'id': f.id,
          'name': f.name,
          'lines': [
            for (final x
                in findings
                    .where((x) => x.filterId == f.id && !x.done)
                    .take(20))
              x.due.isEmpty ? x.title : '${shortDate(x.due)}  ${x.title}',
          ],
        },
    ]);

String shortDate(String iso) =>
    iso.length == 10 ? '${iso.substring(8)}.${iso.substring(5, 7)}' : iso;

class SyncResult {
  final int messages;
  final int findings;
  final List<String> errors;
  const SyncResult(this.messages, this.findings, this.errors);
}

/// Связывает хранилище с телефоном: ключи, уведомления, виджеты.
class Engine {
  final Store store;
  Engine(this.store);

  static const _native = MethodChannel('svodka/native');
  static const _secrets = FlutterSecureStorage();

  // ---- нейросеть ----
  Future<AiConfig?> aiConfig() async {
    final s = await _secrets.read(key: 'ai');
    return s == null ? null : AiConfig.fromJson(jsonDecode(s));
  }

  Future<void> saveAi(AiConfig c) async {
    await _secrets.write(key: 'ai', value: jsonEncode(c.toJson()));
    await store.set('bg_fails', '0');
  }

  // ---- источники ----
  Future<String?> botToken() => _secrets.read(key: 'tg');
  Future<void> saveBot(String? token, [String name = '']) async {
    if (token == null) {
      await _secrets.delete(key: 'tg');
    } else {
      await _secrets.write(key: 'tg', value: token);
    }
    await store.set('tg_name', name);
    await store.set('tg_offset', '0');
  }

  Future<List<AppSource>> apps() async =>
      AppSource.decode(await store.get('apps'));

  Future<void> saveApps(List<AppSource> list) async {
    await store.set('apps', jsonEncode(list));
    await pushApps();
  }

  /// Передаёт выбор приложений и чатов перехватчику уведомлений.
  Future<void> pushApps() async {
    if (!Platform.isAndroid) return;
    await _native.invokeMethod('setSources', jsonEncode(await apps()));
  }

  // ---- подключённые платформы ----
  Future<List<Connector>> connectors() async =>
      Connector.decode(await store.get('connectors'));

  Future<void> saveConnector(Connector c, Map<String, String> secrets) async {
    await _secrets.write(key: 'conn_${c.id}', value: jsonEncode(secrets));
    await store.set('connectors', jsonEncode([...await connectors(), c]));
  }

  Future<void> deleteConnector(String id) async {
    await store.set(
      'connectors',
      jsonEncode([
        for (final c in await connectors())
          if (c.id != id) c,
      ]),
    );
    await _secrets.delete(key: 'conn_$id');
  }

  Future<Map<String, String>> _connectorSecrets(String id) async =>
      (jsonDecode(await _secrets.read(key: 'conn_$id') ?? '{}') as Map)
          .cast<String, String>();

  Future<Directory> imagesDir() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/images');

  Future<void> deleteMessage(Message m) async {
    await store.deleteMessage(m.id);
    if (m.image.isEmpty) return;
    final f = File(m.image);
    if (await f.exists()) await f.delete();
  }

  Future<bool> canReadNotifications() async =>
      await _native.invokeMethod<bool>('hasAccess') ?? false;
  Future<void> openNotificationAccess() => _native.invokeMethod('openAccess');
  Future<List<AppSource>> installedApps() async => [
    for (final a in await _native.invokeListMethod<Map>('listApps') ?? [])
      AppSource(a['package'] as String, a['label'] as String),
  ];

  // ---- работа ----
  Future<int> collect(List<String> errors) async {
    var n = 0;
    final base = await getApplicationSupportDirectory();
    final images = await imagesDir();
    n += await importInbox(
      store,
      Directory('${base.path}/inbox'),
      await apps(),
      images,
    );
    final token = await botToken();
    if (token != null) {
      try {
        n += await TelegramBot(token).fetch(store, images);
      } on SourceException catch (e) {
        errors.add(e.message);
      }
    }
    for (final c in await connectors()) {
      if (c.option.method != Method.api) continue;
      try {
        final list = await ConnectorRunner(
          c,
          await _connectorSecrets(c.id),
        ).run();
        for (final m in list) {
          if (await store.addMessage(m)) n++;
        }
      } on SourceException catch (e) {
        errors.add(e.message);
      }
    }
    return n;
  }

  /// [readPage] открывает сайт в браузере приложения; в фоне его нет.
  Future<SyncResult> sync({
    Future<String> Function(Connector)? readPage,
  }) async {
    final errors = <String>[];
    var n = await collect(errors);
    for (final c in await connectors()) {
      if (c.option.method != Method.web || readPage == null) continue;
      try {
        final m = pageMessage(c, await readPage(c), DateTime.now());
        if (await store.addMessage(m)) n++;
      } on SourceException catch (e) {
        errors.add(e.message);
      }
    }
    var found = 0;
    final cfg = await aiConfig();
    if (cfg != null) {
      try {
        found = await runFilters(store, Ai(cfg));
        await store.set('bg_fails', '0');
      } on AiException catch (e) {
        errors.add(e.message);
      }
    }
    await updateWidgets();
    return SyncResult(n, found, errors);
  }

  /// Фоновый запуск. После трёх ошибок нейросети подряд перестаёт её дёргать,
  /// чтобы не тратить деньги впустую; ручное обновление снимает паузу.
  Future<void> backgroundSync() async {
    final fails = int.tryParse(await store.get('bg_fails') ?? '') ?? 0;
    await collect([]);
    final cfg = await aiConfig();
    if (cfg != null && fails < 3) {
      try {
        await runFilters(store, Ai(cfg));
        await store.set('bg_fails', '0');
      } on AiException {
        await store.set('bg_fails', '${fails + 1}');
      }
    }
    await updateWidgets();
  }

  Future<void> updateWidgets() async {
    if (!Platform.isAndroid) return; // на iPhone виджет ещё не сделан
    await HomeWidget.saveWidgetData<String>(
      'filters',
      widgetPayload(await store.filters(), await store.findings()),
    );
    await HomeWidget.updateWidget(
      qualifiedAndroidName: 'com.danplan.svodka.SvodkaWidget',
    );
  }

  Future<void> addWidget() => HomeWidget.requestPinWidget(
    qualifiedAndroidName: 'com.danplan.svodka.SvodkaWidget',
  );
}
