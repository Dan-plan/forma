import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:home_widget/home_widget.dart';
import 'package:path_provider/path_provider.dart';

import 'ai.dart';
import 'sources.dart';
import 'store.dart';

const batchSize = 30;

/// Прогоняет непроверенные сообщения через нейросеть. Возвращает число находок.
Future<int> runFilters(Store store, Ai ai, {DateTime? now}) async {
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
      final items = await ai.analyze(g.value, batch, now ?? DateTime.now());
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
    await _native.invokeMethod('setPackages', [
      for (final s in list) s.package,
    ]);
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
    n += await importInbox(
      store,
      Directory('${base.path}/inbox'),
      await apps(),
    );
    final token = await botToken();
    if (token != null) {
      try {
        n += await TelegramBot(token).fetch(store);
      } on SourceException catch (e) {
        errors.add(e.message);
      }
    }
    return n;
  }

  Future<SyncResult> sync() async {
    final errors = <String>[];
    final n = await collect(errors);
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
