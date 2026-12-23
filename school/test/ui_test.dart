import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:svodka/ai.dart';
import 'package:svodka/app.dart';
import 'package:svodka/engine.dart';
import 'package:svodka/store.dart';

/// SHOTS=папка сохраняет снимки экранов, FONTS=папка с Roboto и иконками.
final shots = Platform.environment['SHOTS'];
final fonts = Platform.environment['FONTS'];

Future<void> shot(WidgetTester t, String name) async {
  if (shots == null) return;
  await t.runAsync(() async {
    final b = t.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('shot')),
    );
    final img = await b.toImage(pixelRatio: 2);
    final d = await img.toByteData(format: ui.ImageByteFormat.png);
    File('$shots/$name.png').writeAsBytesSync(d!.buffer.asUint8List());
  });
}

void main() {
  sqfliteFfiInit();

  testWidgets('главный путь: находки, отметка, новое правило, подключения', (
    t,
  ) async {
    if (fonts != null) {
      for (final (family, file) in [
        ('Roboto', 'Roboto-Regular.ttf'),
        ('MaterialIcons', 'MaterialIcons-Regular.otf'),
      ]) {
        final data = File('$fonts/$file').readAsBytesSync();
        await (FontLoader(
          family,
        )..addFont(Future.value(ByteData.sublistView(data)))).load();
      }
    }
    for (final c in [
      'svodka/native',
      'plugins.it_nomads.com/flutter_secure_storage',
    ]) {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(c),
        (_) async => null,
      );
    }
    t.view.physicalSize = const Size(390 * 3, 800 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);

    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 300));
      }
    }

    final s = (await t.runAsync(
      () => Store.open(databaseFactoryFfiNoIsolate, inMemoryDatabasePath),
    ))!;
    final now = DateTime.now();
    await t.runAsync(() async {
      final f = await s.addFilter(
        'Домашка',
        'Домашние задания: предмет, что сделать, к какому дню',
      );
      final g = await s.addFilter(
        'Собрания и деньги',
        'Собрания, сборы денег, экскурсии',
      );
      Future<void> m(String label, String chat, String who, String text) =>
          s.addMessage(
            Message(
              source: label,
              label: label,
              chat: chat,
              sender: who,
              text: text,
              time: now,
              key: text,
            ),
          );
      await m(
        'Viber',
        '7Б родители',
        'Анна Петровна',
        'Завтра математика стр. 45, номера 3–7. Принести циркуль.',
      );
      await m(
        'Telegram',
        'Школа',
        'Ольга',
        'В пятницу экскурсия в музей, сдаём по 150 до четверга.',
      );
      await m(
        'Журнал',
        '',
        '',
        'История: прочитать параграф 12, ответить на вопросы.',
      );
      final fs = await s.filters();
      await s.commit(fs, 3, [
        Finding(
          filterId: f,
          messageId: 1,
          title: 'Математика: стр. 45, № 3–7',
          details: 'Принести циркуль',
          due: isoDate(now.add(const Duration(days: 1))),
        ),
        Finding(
          filterId: g,
          messageId: 2,
          title: 'Сдать 150 на экскурсию в музей',
          details: 'Экскурсия в пятницу',
          due: isoDate(now.add(const Duration(days: 2))),
        ),
        Finding(
          filterId: f,
          messageId: 3,
          title: 'История: параграф 12',
          details: 'Ответить на вопросы',
        ),
      ]);
    });

    await t.pumpWidget(
      RepaintBoundary(
        key: const Key('shot'),
        child: SvodkaApp(engine: Engine(s), autoSync: false),
      ),
    );
    await settle();
    expect(find.text('Математика: стр. 45, № 3–7'), findsOneWidget);
    expect(find.text('завтра'), findsOneWidget);
    await shot(t, '1-summary');

    await t.tap(find.byType(Checkbox).first);
    await settle();
    expect(find.text('Математика: стр. 45, № 3–7'), findsNothing);

    await t.tap(find.text('Сообщения'));
    await settle();
    await shot(t, '2-feed');
    await t.enterText(find.byType(TextField), 'музей');
    await settle();
    expect(find.byType(ListTile), findsOneWidget);

    await t.tap(find.text('Правила'));
    await settle();
    await t.tap(find.text('Новое правило'));
    await settle();
    await shot(t, '3-rule');
    await t.tap(find.text('Отмена'));
    await settle();

    await t.tap(find.text('Подключения'));
    await settle();
    await shot(t, '4-connections');
    await t.tap(find.text('Подключить любую платформу'));
    await settle();
    await t.enterText(find.byType(TextField).first, 'Журнал');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (c) async => c.method == 'Clipboard.getData'
          ? {
              'text': '{"options":[{"method":"web","explain":"Приложение будет читать страницу дневника.","steps":["Нажмите «Подключить» и войдите","Откройте страницу с заданиями"],"url":"https://j.example/"},{"method":"notifications","explain":"Текст из уведомлений приложения."}]}',
            }
          : null,
    );
    await settle();
    await t.tap(find.text('Вставить ответ'));
    await settle();
    expect(find.text('Чтение сайта после входа'), findsOneWidget);
    expect(
      find.text('Подключить'),
      findsOneWidget,
    ); // уведомления только на Android
    await shot(t, '6-connect');
    await t.pageBack();
    await settle();

    await t.tap(find.text('Не подключена'));
    await settle();
    expect(find.text('Gemini'), findsOneWidget);
    expect(find.text('Проверить ключ'), findsOneWidget);
    await shot(t, '5-ai');
    await t.pumpWidget(const SizedBox());
    await t.runAsync(s.db.close);
  });
}
