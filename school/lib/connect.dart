import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'ai.dart';
import 'browser.dart';
import 'connectors.dart';
import 'engine.dart';
import 'sources.dart' show SourceException;

/// Мастер подключения: нейросеть подбирает способы для любой платформы.
/// Возвращает способ, если его настраивают на экране подключений.
class ConnectPage extends StatefulWidget {
  final Engine engine;
  final bool android;
  const ConnectPage({super.key, required this.engine, required this.android});
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final name = TextEditingController(), about = TextEditingController();
  List<ConnectorOption> options = [];
  bool busy = false;
  String? error;

  String get platform => name.text.trim();

  @override
  void initState() {
    super.initState();
    name.addListener(() => setState(() {}));
  }

  Future<void> ask(String request) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final cfg = await widget.engine.aiConfig();
      if (cfg == null) {
        throw AiException(
          'Сначала подключите нейросеть или скопируйте инструкцию в любую другую',
        );
      }
      final list = parseOptions(await Ai(cfg).ask(connectorPrompt, request));
      if (mounted) setState(() => options = list);
    } on AiException catch (e) {
      if (mounted) setState(() => error = e.message);
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> paste() async {
    final raw = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted) return;
    setState(() {
      try {
        options = parseOptions(raw);
        error = null;
      } on AiException catch (_) {
        error = 'В буфере обмена нет ответа нейросети. Скопируйте его целиком и попробуйте ещё раз';
      }
    });
  }

  Future<void> use(ConnectorOption o) async {
    switch (o.method) {
      case Method.api:
        final r = await Navigator.push<Object>(
          context,
          MaterialPageRoute(
            builder: (_) =>
                ApiSetupPage(engine: widget.engine, name: platform, option: o),
          ),
        );
        if (!mounted) return;
        if (r is String) {
          await ask(connectorFix(platform, o, r));
        } else if (r == true) {
          Navigator.pop(context, o);
        }
      case Method.web:
        if (await openSite(context, widget.engine, platform, o.url) &&
            mounted) {
          Navigator.pop(context, o);
        }
      case _:
        Navigator.pop(context, o);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Подключить платформу')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: name,
          enabled: !busy,
          decoration: const InputDecoration(
            labelText: 'Название платформы',
            hintText: 'Viber, электронный журнал, сайт кружка…',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: about,
          enabled: !busy,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(
            labelText: 'Что известно (необязательно)',
            hintText: 'Адрес сайта, страна, что хотите получать',
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: busy || platform.isEmpty
              ? null
              : () => ask(connectorRequest(platform, about.text)),
          icon: const Icon(Icons.auto_awesome),
          label: Text(busy ? 'Ищу способы…' : 'Подобрать способы'),
        ),
        const SizedBox(height: 16),
        const Text(
          'Или спросите другую нейросеть, например с поиском в интернете: '
          'отправьте ей инструкцию, а ответ вставьте сюда.',
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: platform.isEmpty
                  ? null
                  : () async {
                      await Clipboard.setData(
                        ClipboardData(
                          text:
                              '$connectorPrompt\n${connectorRequest(platform, about.text)}',
                        ),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Инструкция скопирована'),
                          ),
                        );
                      }
                    },
              icon: const Icon(Icons.copy),
              label: const Text('Скопировать инструкцию'),
            ),
            TextButton.icon(
              onPressed: busy || platform.isEmpty ? null : paste,
              icon: const Icon(Icons.content_paste),
              label: const Text('Вставить ответ'),
            ),
          ],
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        for (final o in options) _option(o),
      ],
    ),
  );

  Widget _option(ConnectorOption o) {
    final unavailable = o.method == Method.notifications && !widget.android;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              o.method.title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(o.explain),
            for (final (i, s) in o.steps.indexed)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${i + 1}. $s'),
              ),
            if (unavailable)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('На iPhone этот способ не работает.'),
              )
            else if (o.method != Method.manual)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: FilledButton.tonal(
                  onPressed: busy ? null : () => use(o),
                  child: const Text('Подключить'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Открывает сайт для входа и запоминает выбранную страницу.
Future<bool> openSite(
  BuildContext context,
  Engine engine,
  String name,
  String url,
) async {
  final page = await Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => BrowserPage(url: url, title: name),
    ),
  );
  if (page == null) return false;
  final option = ConnectorOption.parse({'method': 'web', 'url': page});
  if (option == null) return false;
  await engine.saveConnector(Connector(newConnectorId(), name, option), {});
  return true;
}

String newConnectorId() => DateTime.now().microsecondsSinceEpoch.toString();

/// Ввод ключей и пробный запуск. Возвращает true после сохранения или текст
/// ошибки, если пользователь попросил нейросеть исправить подключение.
class ApiSetupPage extends StatefulWidget {
  final Engine engine;
  final String name;
  final ConnectorOption option;
  const ApiSetupPage({
    super.key,
    required this.engine,
    required this.name,
    required this.option,
  });
  @override
  State<ApiSetupPage> createState() => _ApiSetupPageState();
}

class _ApiSetupPageState extends State<ApiSetupPage> {
  late final values = {
    for (final f in widget.option.fields) f.id: TextEditingController(),
  };
  late final connector = Connector(
    newConnectorId(),
    widget.name,
    widget.option,
  );
  bool busy = false;
  String? error;
  List<String>? samples;

  Map<String, String> get secrets => {
    for (final e in values.entries) e.key: e.value.text.trim(),
  };

  Future<void> test() async {
    setState(() {
      busy = true;
      error = null;
      samples = null;
    });
    try {
      final list = await ConnectorRunner(connector, secrets).run();
      samples = [for (final m in list) m.text];
    } on SourceException catch (e) {
      error = e.message;
    } catch (_) {
      // Описание от нейросети может оказаться составлено неверно.
      error = 'Подключение описано с ошибкой';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.name)),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Данные будут отправлены на: ${widget.option.hosts.join(', ')}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        const Text(
          'Это подключение составила нейросеть. Вводите ключи, только если узнаёте адрес сайта.',
        ),
        for (final f in widget.option.fields) ...[
          const SizedBox(height: 16),
          TextField(
            controller: values[f.id],
            enabled: !busy,
            obscureText: true,
            onChanged: (_) => setState(() => samples = null),
            decoration: InputDecoration(
              labelText: f.title,
              helperText: f.help.isEmpty ? null : f.help,
              helperMaxLines: 4,
            ),
          ),
        ],
        const SizedBox(height: 16),
        if (samples == null)
          FilledButton(
            onPressed: busy ? null : test,
            child: Text(busy ? 'Проверяю…' : 'Проверить'),
          ),
        if (error != null) ...[
          const SizedBox(height: 12),
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, error),
            icon: const Icon(Icons.auto_awesome),
            label: const Text('Исправить с нейросетью'),
          ),
        ],
        if (samples case final list?) ...[
          Text(
            list.isEmpty
                ? 'Связь есть, но сейчас там пусто'
                : 'Получено записей: ${list.length}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final s in list.take(3))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(s, maxLines: 4, overflow: TextOverflow.ellipsis),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () async {
              await widget.engine.saveConnector(connector, secrets);
              if (context.mounted) Navigator.pop(context, true);
            },
            child: const Text('Сохранить'),
          ),
        ],
      ],
    ),
  );
}
