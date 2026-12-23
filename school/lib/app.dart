import 'dart:async';
import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'ai.dart';
import 'browser.dart';
import 'connect.dart';
import 'connectors.dart';
import 'engine.dart';
import 'sources.dart';
import 'store.dart';

class SvodkaApp extends StatelessWidget {
  final Engine engine;
  final bool autoSync;
  const SvodkaApp({super.key, required this.engine, this.autoSync = true});

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF2F5BD0),
        brightness: b,
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    );
    return MaterialApp(
      title: 'Сводка',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: Home(engine: engine, autoSync: autoSync),
    );
  }
}

class Home extends StatefulWidget {
  final Engine engine;
  final bool autoSync;
  const Home({super.key, required this.engine, required this.autoSync});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  int tab = 0;
  bool busy = false;
  List<Message> messages = [];
  List<Filter> filters = [];
  List<Finding> findings = [];
  int? onlyFilter;
  bool showDone = false;
  String? onlySource;
  String query = '';
  final reader = PageReader();

  Store get store => widget.engine.store;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reload();
    if (widget.autoSync) sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed && widget.autoSync) sync();
  }

  Future<void> reload() async {
    final m = await store.messages();
    final f = await store.filters();
    final x = await store.findings();
    if (!mounted) return;
    setState(() {
      messages = m;
      filters = f;
      findings = x;
      if (!f.any((e) => e.id == onlyFilter)) onlyFilter = null;
      if (!m.any((e) => e.label == onlySource)) onlySource = null;
    });
  }

  Future<void> sync({bool manual = false}) async {
    if (busy) return;
    setState(() => busy = true);
    String? note;
    try {
      final r = await widget.engine.sync(readPage: reader.read);
      if (r.errors.isNotEmpty) {
        note = r.errors.join('\n');
      } else if (manual) {
        note = await widget.engine.aiConfig() == null
            ? 'Собрано новых: ${r.messages}. Подключите нейросеть, чтобы их отфильтровать'
            : 'Новых сообщений: ${r.messages}, важного: ${r.findings}';
      }
    } catch (e) {
      note = 'Не удалось обновить: $e';
    }
    await reload();
    if (!mounted) return;
    setState(() => busy = false);
    if (note != null) toast(note);
  }

  void toast(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  /// Изменение данных, после которого виджеты тоже должны обновиться.
  Future<void> change(Future<void> Function() f) async {
    await f();
    await reload();
    await widget.engine.updateWidgets();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      // Сайты загружаются под основным экраном, пользователь их не видит.
      Positioned.fill(child: PageReaderView(reader)),
      _screen(),
    ],
  );

  Widget _screen() => Scaffold(
    appBar: AppBar(
      title: Text(
        const ['Сводка', 'Все сообщения', 'Правила', 'Подключения'][tab],
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(3),
        child: busy
            ? const LinearProgressIndicator(minHeight: 3)
            : const SizedBox(height: 3),
      ),
      actions: [
        IconButton(
          tooltip: 'Собрать и отфильтровать',
          onPressed: busy ? null : () => sync(manual: true),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: switch (tab) {
      0 => _summary(),
      1 => _feed(),
      2 => _rules(),
      _ => Connections(engine: widget.engine, onChanged: sync),
    },
    floatingActionButton: switch (tab) {
      1 => FloatingActionButton.extended(
        onPressed: _add,
        icon: const Icon(Icons.add),
        label: const Text('Добавить'),
      ),
      2 => FloatingActionButton.extended(
        onPressed: () => _editRule(null),
        icon: const Icon(Icons.add),
        label: const Text('Новое правило'),
      ),
      _ => null,
    },
    bottomNavigationBar: NavigationBar(
      selectedIndex: tab,
      onDestinationSelected: (i) => setState(() => tab = i),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.checklist), label: 'Сводка'),
        NavigationDestination(
          icon: Icon(Icons.forum_outlined),
          label: 'Сообщения',
        ),
        NavigationDestination(
          icon: Icon(Icons.filter_alt_outlined),
          label: 'Правила',
        ),
        NavigationDestination(icon: Icon(Icons.link), label: 'Подключения'),
      ],
    ),
  );

  Widget _chips(List<Widget> chips) => SizedBox(
    height: 52,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: chips.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (_, i) => Center(child: chips[i]),
    ),
  );

  // ---- сводка ----
  Widget _summary() {
    if (filters.isEmpty) {
      return Hint(
        icon: Icons.filter_alt_outlined,
        title: 'Напишите, что для вас важно',
        text:
            'Например: «домашние задания и к какому дню». Нейросеть будет '
            'искать это в сообщениях и складывать сюда.',
        button: 'Создать правило',
        onTap: () => _editRule(null),
      );
    }
    final list = [
      for (final x in findings)
        if (x.done == showDone &&
            (onlyFilter == null || x.filterId == onlyFilter))
          x,
    ];
    return Column(
      children: [
        _chips([
          ChoiceChip(
            label: const Text('Всё'),
            selected: onlyFilter == null,
            onSelected: (_) => setState(() => onlyFilter = null),
          ),
          for (final f in filters)
            ChoiceChip(
              label: Text(f.name),
              selected: onlyFilter == f.id,
              onSelected: (_) => setState(() => onlyFilter = f.id),
            ),
          FilterChip(
            label: const Text('Выполненные'),
            selected: showDone,
            onSelected: (v) => setState(() => showDone = v),
          ),
        ]),
        Expanded(
          child: list.isEmpty
              ? Hint(
                  icon: Icons.inbox_outlined,
                  title: showDone
                      ? 'Выполненного пока нет'
                      : 'Важного пока нет',
                  text: 'Источники и нейросеть настраиваются в «Подключениях».',
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: list.length,
                  itemBuilder: (_, i) => _finding(list[i]),
                ),
        ),
      ],
    );
  }

  Widget _finding(Finding x) {
    final cs = Theme.of(context).colorScheme;
    final name = filters.where((f) => f.id == x.filterId).firstOrNull?.name;
    final late =
        !x.done &&
        x.due.isNotEmpty &&
        x.due.compareTo(isoDate(DateTime.now())) < 0;
    return ListTile(
      leading: Checkbox(
        value: x.done,
        semanticLabel: 'Выполнено',
        onChanged: (v) => change(() => store.setDone(x.id, v!)),
      ),
      title: Text(x.title),
      subtitle: Text([if (x.details.isNotEmpty) x.details, ?name].join('\n')),
      trailing: x.due.isEmpty
          ? null
          : Text(
              dueLabel(x.due, DateTime.now()),
              style: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(color: late ? cs.error : cs.primary),
            ),
      onTap: () async {
        final m = await store.message(x.messageId);
        if (m != null) _openMessage(m);
      },
    );
  }

  // ---- все сообщения ----
  Widget _feed() {
    if (messages.isEmpty) {
      return Hint(
        icon: Icons.forum_outlined,
        title: 'Сообщений пока нет',
        text: 'Подключите приложения или Telegram-бота, либо вставьте текст вручную.',
        button: 'К подключениям',
        onTap: () => setState(() => tab = 3),
      );
    }
    final q = query.toLowerCase();
    final list = [
      for (final m in messages)
        if ((onlySource == null || m.label == onlySource) &&
            '${m.chat} ${m.sender} ${m.text}'.toLowerCase().contains(q))
          m,
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Поиск',
              isDense: true,
            ),
            onChanged: (v) => setState(() => query = v),
          ),
        ),
        _chips([
          ChoiceChip(
            label: const Text('Все'),
            selected: onlySource == null,
            onSelected: (_) => setState(() => onlySource = null),
          ),
          for (final s in {for (final m in messages) m.label})
            ChoiceChip(
              label: Text(s),
              selected: onlySource == s,
              onSelected: (_) => setState(() => onlySource = s),
            ),
        ]),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 88),
            itemCount: list.length,
            itemBuilder: (_, i) {
              final m = list[i];
              return ListTile(
                leading: m.image.isEmpty
                    ? null
                    : const Icon(Icons.image_outlined),
                title: Text(
                  m.unread && m.text.isEmpty
                      ? 'Картинка ещё не прочитана'
                      : m.text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(origin(m)),
                onTap: () => _openMessage(m),
              );
            },
          ),
        ),
      ],
    );
  }

  void _openMessage(Message m) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(origin(m), style: Theme.of(c).textTheme.labelLarge),
            const SizedBox(height: 12),
            if (m.image.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Image.file(
                  File(m.image),
                  height: 280,
                  errorBuilder: (_, _, _) => const Text('Файл не найден'),
                ),
              ),
            SelectableText(m.text, style: Theme.of(c).textTheme.bodyLarge),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () {
                Navigator.pop(c);
                change(() => widget.engine.deleteMessage(m));
              },
              icon: const Icon(Icons.delete_outline),
              label: const Text('Удалить сообщение'),
            ),
            if (m.image.isNotEmpty && !m.unread)
              TextButton.icon(
                onPressed: () async {
                  Navigator.pop(c);
                  await store.rereadImage(m.id);
                  await sync();
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Прочитать картинку заново'),
              ),
          ],
        ),
      ),
    ),
  );

  void _add() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.content_paste),
            title: const Text('Текст'),
            onTap: () {
              Navigator.pop(c);
              _addMessage();
            },
          ),
          ListTile(
            leading: const Icon(Icons.image_outlined),
            title: const Text('Фото или скриншоты'),
            subtitle: const Text('Нейросеть прочитает, что на них'),
            onTap: () {
              Navigator.pop(c);
              _addImages();
            },
          ),
        ],
      ),
    ),
  );

  Future<void> _addImages() async {
    final picked = await ImagePicker().pickMultiImage(
      maxWidth: 2000,
      maxHeight: 2000,
      imageQuality: 88,
    );
    if (picked.isEmpty) return;
    final dir = await widget.engine.imagesDir();
    await dir.create(recursive: true);
    for (final (i, x) in picked.indexed) {
      final now = DateTime.now();
      final id = '${now.microsecondsSinceEpoch}-$i';
      final path = '${dir.path}/$id.jpg';
      await x.saveTo(path);
      await store.addMessage(
        Message(
          source: 'manual',
          label: 'Вручную',
          text: '',
          time: now,
          key: 'manual|$id',
          image: path,
        ),
      );
    }
    await sync();
  }

  Future<void> _addMessage() async {
    final text = TextEditingController(), from = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Добавить сообщение'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: text,
              autofocus: true,
              minLines: 4,
              maxLines: 10,
              decoration: const InputDecoration(labelText: 'Текст'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: from,
              decoration: const InputDecoration(
                labelText: 'Откуда (необязательно)',
              ),
            ),
          ],
        ),
        actions: _dialogActions(c, 'Добавить'),
      ),
    );
    if (ok != true || text.text.trim().isEmpty) return;
    final now = DateTime.now();
    await store.addMessage(
      Message(
        source: 'manual',
        label: 'Вручную',
        chat: from.text.trim(),
        text: text.text,
        time: now,
        key: 'manual|${now.microsecondsSinceEpoch}',
      ),
    );
    await sync();
  }

  // ---- правила ----
  Widget _rules() => filters.isEmpty
      ? const Hint(
          icon: Icons.filter_alt_outlined,
          title: 'Правил пока нет',
          text:
              'Правило пишется обычными словами, как просьба человеку. '
              'Каждое можно вывести в отдельный виджет.',
        )
      : ListView(
          padding: const EdgeInsets.only(bottom: 88),
          children: [
            for (final f in filters)
              ListTile(
                title: Text(f.name),
                subtitle: Text(
                  f.prompt,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Switch(
                  value: f.enabled,
                  onChanged: (v) => change(() => store.enableFilter(f.id, v)),
                ),
                onTap: () => _editRule(f),
              ),
          ],
        );

  Future<void> _editRule(Filter? f) async {
    final name = TextEditingController(text: f?.name);
    final prompt = TextEditingController(text: f?.prompt);
    final r = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(f == null ? 'Новое правило' : 'Правило'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(
                labelText: 'Название',
                hintText: 'Домашка',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: prompt,
              minLines: 4,
              maxLines: 10,
              decoration: const InputDecoration(
                labelText: 'Что искать',
                alignLabelWithHint: true,
                hintText:
                    'Домашние задания: предмет, что сделать и к какому дню. '
                    'Обсуждения родителей не нужны.',
              ),
            ),
            if (f != null)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'Если изменить текст правила, нейросеть заново проверит все собранные сообщения.',
                ),
              ),
          ],
        ),
        actions: [
          if (f != null)
            TextButton(
              onPressed: () => Navigator.pop(c, 'delete'),
              child: const Text('Удалить'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, 'save'),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    final n = name.text.trim(), p = prompt.text.trim();
    if (r == 'delete') {
      await change(() => store.deleteFilter(f!.id));
    } else if (r == 'save') {
      if (n.isEmpty || p.isEmpty) return toast('Нужны и название, и описание');
      await (f == null ? store.addFilter(n, p) : store.editFilter(f, n, p));
      await sync();
    }
  }
}

List<Widget> _dialogActions(BuildContext c, String ok) => [
  TextButton(
    onPressed: () => Navigator.pop(c, false),
    child: const Text('Отмена'),
  ),
  FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
];

String origin(Message m) {
  final t = m.time;
  String two(int n) => '$n'.padLeft(2, '0');
  return [
    m.label,
    if (m.chat.isNotEmpty) m.chat,
    if (m.sender.isNotEmpty) m.sender,
    '${two(t.day)}.${two(t.month)} ${two(t.hour)}:${two(t.minute)}',
  ].join(' · ');
}

String dueLabel(String iso, DateTime now) {
  if (iso == isoDate(now)) return 'сегодня';
  if (iso == isoDate(DateTime(now.year, now.month, now.day + 1))) {
    return 'завтра';
  }
  return shortDate(iso);
}

class Hint extends StatelessWidget {
  final IconData icon;
  final String title, text;
  final String? button;
  final VoidCallback? onTap;
  const Hint({
    super.key,
    required this.icon,
    required this.title,
    required this.text,
    this.button,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        children: [
          Icon(icon, size: 40, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text(
            title,
            style: Theme.of(context).textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center),
          if (button != null) ...[
            const SizedBox(height: 20),
            FilledButton(onPressed: onTap, child: Text(button!)),
          ],
        ],
      ),
    ),
  );
}

/// Источники, нейросеть и виджеты.
class Connections extends StatefulWidget {
  final Engine engine;
  final Future<void> Function() onChanged;
  const Connections({super.key, required this.engine, required this.onChanged});
  @override
  State<Connections> createState() => _ConnectionsState();
}

class _ConnectionsState extends State<Connections> with WidgetsBindingObserver {
  AiConfig? ai;
  List<AppSource> apps = [];
  List<Connector> connectors = [];
  String botName = '';
  bool access = false;

  Engine get e => widget.engine;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) {
      load(); // вернулись из настроек телефона
    }
  }

  Future<void> load() async {
    final c = await e.aiConfig();
    final a = await e.apps();
    final k = await e.connectors();
    final b = await e.store.get('tg_name') ?? '';
    final ok = Platform.isAndroid && await e.canReadNotifications();
    if (!mounted) return;
    setState(() {
      ai = c;
      apps = a;
      connectors = k;
      botName = b;
      access = ok;
    });
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.only(bottom: 24),
    children: [
      _header('Нейросеть'),
      ListTile(
        leading: const Icon(Icons.auto_awesome),
        title: Text(ai?.kind.title ?? 'Не подключена'),
        subtitle: Text(
          ai?.model ?? 'Gemini, Claude, OpenAI или другая по вашему ключу',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () async {
          final saved = await showDialog<AiConfig>(
            context: context,
            builder: (_) => AiDialog(current: ai),
          );
          if (saved == null) return;
          await e.saveAi(saved);
          await load();
          await widget.onChanged();
        },
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(
          'Тексты собранных сообщений отправляются в выбранную нейросеть. '
          'Поэтому подключайте только нужные чаты.',
        ),
      ),
      _header('Платформы'),
      ListTile(
        leading: const Icon(Icons.add_link),
        title: const Text('Подключить любую платформу'),
        subtitle: const Text('Нейросеть подберёт способы и подскажет шаги'),
        trailing: const Icon(Icons.chevron_right),
        onTap: _connect,
      ),
      ListTile(
        leading: const Icon(Icons.language),
        title: const Text('Добавить сайт'),
        subtitle: const Text('Войдите один раз, дальше он читается сам'),
        trailing: const Icon(Icons.chevron_right),
        onTap: _addSite,
      ),
      for (final c in connectors)
        ListTile(
          leading: Icon(
            c.option.method == Method.web ? Icons.language : Icons.sync,
          ),
          title: Text(c.name),
          subtitle: Text(
            c.option.method == Method.web
                ? '${Uri.parse(c.option.url).host}, при открытии приложения'
                : c.option.hosts.join(', '),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _editConnector(c),
        ),
      _header('Уведомления приложений'),
      if (!Platform.isAndroid)
        const ListTile(
          leading: Icon(Icons.info_outline),
          title: Text('На iPhone недоступно'),
          subtitle: Text(
            'Apple не даёт читать чужие уведомления. Используйте Telegram-бота '
            'или вставляйте текст вручную.',
          ),
        )
      else ...[
        if (!access)
          ListTile(
            leading: Icon(
              Icons.warning_amber,
              color: Theme.of(context).colorScheme.error,
            ),
            title: const Text('Нужен доступ к уведомлениям'),
            subtitle: const Text(
              'Нажмите и включите «Сводку» в списке. Собираются только приложения, выбранные ниже.',
            ),
            onTap: e.openNotificationAccess,
          ),
        for (final s in apps)
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined),
            title: Text(s.label),
            subtitle: Text(
              '${s.chats.isEmpty ? 'Все чаты' : 'Только чаты: ${s.chats}'}'
              '${s.hide ? '. Уведомления скрываются' : ''}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _editApp(s),
          ),
        ListTile(
          leading: const Icon(Icons.add),
          title: const Text('Добавить приложение'),
          subtitle: const Text('Viber, Telegram, электронный журнал…'),
          onTap: _addApp,
        ),
      ],
      _header('Telegram-бот'),
      ListTile(
        leading: const Icon(Icons.smart_toy_outlined),
        title: Text(botName.isEmpty ? 'Подключить бота' : '@$botName'),
        subtitle: const Text(
          'Пересылайте ему сообщения или добавьте в школьный чат',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: _editBot,
      ),
      if (Platform.isAndroid) ...[
        _header('Виджеты'),
        ListTile(
          leading: const Icon(Icons.widgets_outlined),
          title: const Text('Добавить виджет на экран'),
          subtitle: const Text('Для каждого виджета выбирается своё правило'),
          onTap: () async {
            await e.updateWidgets();
            await e.addWidget();
          },
        ),
      ],
    ],
  );

  Widget _header(String s) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
    child: Text(
      s,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );

  Future<void> _connect() async {
    final o = await Navigator.push<ConnectorOption>(
      context,
      MaterialPageRoute(
        builder: (_) => ConnectPage(engine: e, android: Platform.isAndroid),
      ),
    );
    if (o == null || !mounted) return;
    await load();
    switch (o.method) {
      case Method.notifications:
        await _addApp();
      case Method.telegramBot:
        await _editBot();
      case _:
        await widget.onChanged();
    }
  }

  Future<void> _addSite() async {
    final name = TextEditingController(), url = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Добавить сайт'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(
                labelText: 'Название',
                hintText: 'Журнал',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Адрес сайта'),
            ),
          ],
        ),
        actions: _dialogActions(c, 'Открыть'),
      ),
    );
    if (ok != true || !mounted) return;
    var u = url.text.trim();
    if (!u.contains('://')) u = 'https://$u';
    final valid = ConnectorOption.parse({'method': 'web', 'url': u}) != null;
    if (!valid || name.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Нужны название и адрес, который начинается с https://',
          ),
        ),
      );
      return;
    }
    if (await openSite(context, e, name.text.trim(), u)) {
      await load();
      await widget.onChanged();
    }
  }

  Future<void> _editConnector(Connector c) async {
    final web = c.option.method == Method.web;
    final r = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(c.name),
        content: const Text(
          'Если отключить, уже собранные сообщения останутся в приложении.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, 'off'),
            child: const Text('Отключить'),
          ),
          if (web)
            TextButton(
              onPressed: () => Navigator.pop(d, 'open'),
              child: const Text('Войти или сменить страницу'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('Готово'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (r == 'off') {
      await e.deleteConnector(c.id);
      await load();
    } else if (r == 'open' &&
        await openSite(context, e, c.name, c.option.url)) {
      await e.deleteConnector(c.id);
      await load();
      await widget.onChanged();
    }
  }

  Future<void> _addApp() async {
    final all = await e.installedApps();
    if (!mounted) return;
    final s = await showModalBottomSheet<AppSource>(
      context: context,
      showDragHandle: true,
      builder: (c) => ListView(
        children: [
          for (final a in all)
            if (!apps.any((x) => x.package == a.package))
              ListTile(title: Text(a.label), onTap: () => Navigator.pop(c, a)),
        ],
      ),
    );
    if (s != null) await _editApp(s);
  }

  Future<void> _editApp(AppSource s) async {
    final chats = TextEditingController(text: s.chats);
    var hide = s.hide;
    final r = await showDialog<bool?>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(s.label),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: chats,
              decoration: const InputDecoration(
                labelText: 'Какие чаты брать',
                hintText: '7Б, школа',
                helperText: 'Слова из названий чатов через запятую. Пусто: все чаты, включая личные.',
                helperMaxLines: 3,
              ),
            ),
            const SizedBox(height: 8),
            StatefulBuilder(
              builder: (_, set) => SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Скрывать уведомления'),
                subtitle: const Text(
                  'Сообщения этих чатов сразу попадают в «Сводку» и не висят на экране',
                ),
                value: hide,
                onChanged: (v) => set(() => hide = v),
              ),
            ),
          ],
        ),
        actions: [
          if (apps.any((x) => x.package == s.package))
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Отключить'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (r == null) return;
    final next = [
      for (final x in apps)
        if (x.package != s.package) x,
      if (r) AppSource(s.package, s.label, chats.text.trim(), hide),
    ];
    await e.saveApps(next);
    await load();
  }

  Future<void> _editBot() async {
    final token = TextEditingController();
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Telegram-бот'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '1. В Telegram откройте @BotFather и отправьте /newbot.\n'
              '2. Скопируйте сюда токен.\n'
              '3. Чтобы бот видел всё в группе, отправьте @BotFather команду '
              '/setprivacy и выберите Disable, затем добавьте бота в группу.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: token,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Токен бота'),
            ),
          ],
        ),
        actions: [
          if (botName.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Отключить'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Подключить'),
          ),
        ],
      ),
    );
    if (r == null) return;
    if (!r) {
      await e.saveBot(null);
    } else {
      final t = token.text.trim();
      if (t.isEmpty) return;
      try {
        await e.saveBot(t, await TelegramBot(t).username());
      } on SourceException catch (x) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(x.message)));
        }
        return;
      }
    }
    await load();
    await widget.onChanged();
  }
}

class AiDialog extends StatefulWidget {
  final AiConfig? current;
  const AiDialog({super.key, this.current});
  @override
  State<AiDialog> createState() => _AiDialogState();
}

class _AiDialogState extends State<AiDialog> {
  late AiKind kind = widget.current?.kind ?? AiKind.gemini;
  late final key = TextEditingController(text: widget.current?.key);
  late final url = TextEditingController(text: widget.current?.customUrl);
  List<String> models = [];
  String? model;
  String? error;
  bool busy = false;

  AiConfig get cfg =>
      AiConfig(kind: kind, key: key.text.trim(), customUrl: url.text);

  /// Модели относятся к конкретному ключу: сменили ключ, нужна новая проверка.
  void reset() => setState(() {
    models = [];
    model = null;
    error = null;
  });

  Future<void> check() async {
    setState(() {
      busy = true;
      error = null;
    });
    final asked = cfg;
    try {
      final list = await Ai(asked).models();
      if (!mounted) return;
      final old = widget.current;
      setState(() {
        models = list;
        model = old?.kind == kind && list.contains(old?.model)
            ? old!.model
            : Ai.suggest(kind, list);
      });
    } on AiException catch (e) {
      if (mounted) setState(() => error = e.message);
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Нейросеть'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<AiKind>(
          initialValue: kind,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Сервис'),
          items: [
            for (final k in AiKind.values)
              DropdownMenuItem(value: k, child: Text(k.title)),
          ],
          onChanged: busy
              ? null
              : (k) {
                  kind = k!;
                  key.clear();
                  reset();
                },
        ),
        if (kind == AiKind.custom) ...[
          const SizedBox(height: 12),
          TextField(
            controller: url,
            enabled: !busy,
            keyboardType: TextInputType.url,
            onChanged: (_) => reset(),
            decoration: const InputDecoration(
              labelText: 'Адрес API',
              hintText: 'https://…/v1',
            ),
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          controller: key,
          enabled: !busy,
          obscureText: true,
          onChanged: (_) => reset(),
          decoration: const InputDecoration(labelText: 'Ключ API'),
        ),
        if (models.isNotEmpty) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: model,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Модель'),
            items: [
              for (final m in models)
                DropdownMenuItem(value: m, child: Text(m)),
            ],
            onChanged: (m) => setState(() => model = m),
          ),
        ],
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      if (model == null)
        FilledButton(
          onPressed: busy ? null : check,
          child: Text(busy ? 'Проверяю…' : 'Проверить ключ'),
        )
      else
        FilledButton(
          onPressed: () => Navigator.pop(context, cfg.withModel(model!)),
          child: const Text('Сохранить'),
        ),
    ],
  );
}
