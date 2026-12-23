import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'connectors.dart';
import 'sources.dart' show SourceException;

/// Текст страницы. Если видно поле пароля, значит, вход слетел.
const _readScript = '''
JSON.stringify({
  login: Array.from(document.querySelectorAll('input[type=password]'))
    .some(e => e.offsetParent !== null),
  text: document.body ? document.body.innerText : ''
})''';

Future<({bool login, String text})> _readPage(WebViewController c) async {
  // Android возвращает строку ещё раз завёрнутой в JSON, iPhone сразу.
  dynamic j = jsonDecode(
    '${await c.runJavaScriptReturningResult(_readScript)}',
  );
  if (j is String) j = jsonDecode(j);
  return (login: j['login'] == true, text: '${j['text']}'.trim());
}

NavigationDecision _httpsOnly(NavigationRequest r) =>
    r.url.startsWith('https://') || r.url.startsWith('about:')
    ? NavigationDecision.navigate
    : NavigationDecision.prevent;

/// Открывает подключённые сайты незаметно для пользователя. Вход, сделанный
/// в [BrowserPage], действует и здесь: куки у них общие.
class PageReader extends ValueNotifier<WebViewController?> {
  PageReader() : super(null);

  Future<String> read(Connector c) async {
    final loaded = Completer<void>();
    final web = WebViewController();
    try {
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: _httpsOnly,
          onPageFinished: (_) {
            if (!loaded.isCompleted) loaded.complete();
          },
        ),
      );
      value = web;
      await web.loadRequest(Uri.parse(c.option.url));
      await loaded.future.timeout(const Duration(seconds: 40));
      // Многие сайты дорисовывают данные после загрузки: ждём, пока текст
      // перестанет меняться, но не дольше 12 секунд.
      var page = await _readPage(web);
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        final next = await _readPage(web);
        final same = next.text == page.text && next.text.isNotEmpty;
        page = next;
        if (same) break;
      }
      if (page.login) {
        throw SourceException('${c.name}: нужно войти на сайт заново');
      }
      if (page.text.isEmpty) {
        throw SourceException('${c.name}: на странице нет текста');
      }
      return page.text;
    } on SourceException {
      rethrow;
    } catch (_) {
      throw SourceException('${c.name}: страница не открылась');
    } finally {
      value = null;
    }
  }
}

class PageReaderView extends StatelessWidget {
  final PageReader reader;
  const PageReaderView(this.reader, {super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: reader,
    builder: (_, c, _) => c == null
        ? const SizedBox()
        : ExcludeSemantics(
            child: IgnorePointer(
              child: WebViewWidget(key: ObjectKey(c), controller: c),
            ),
          ),
  );
}

/// Встроенный браузер: пользователь сам входит и выбирает страницу.
/// Возвращает адрес страницы, которую нужно читать.
class BrowserPage extends StatefulWidget {
  final String url, title;
  const BrowserPage({super.key, required this.url, required this.title});
  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  final web = WebViewController();
  String host = '';
  int progress = 0;

  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    await web.setJavaScriptMode(JavaScriptMode.unrestricted);
    await web.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: _httpsOnly,
        onProgress: (p) {
          if (mounted) setState(() => progress = p);
        },
        onUrlChange: (u) {
          if (mounted) {
            setState(() => host = Uri.tryParse(u.url ?? '')?.host ?? '');
          }
        },
      ),
    );
    await web.loadRequest(Uri.parse(widget.url));
  }

  Future<void> choose() async {
    final url = await web.currentUrl();
    ({bool login, String text})? page;
    try {
      page = await _readPage(web);
    } catch (_) {}
    if (!mounted) return;
    final problem = page == null || page.text.isEmpty
        ? 'На этой странице не видно текста. Подождите загрузки или откройте другую'
        : page.login
        ? 'Сначала войдите на сайт'
        : null;
    if (problem != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    Navigator.pop(context, url);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (did, _) async {
      if (did) return;
      if (await web.canGoBack()) {
        await web.goBack();
      } else if (context.mounted) {
        Navigator.pop(context);
      }
    },
    child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: 'Закрыть',
          onPressed: () => Navigator.pop(context),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title),
            // Адрес виден всегда, чтобы было понятно, где вводится пароль.
            Text(host, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: progress < 100
              ? LinearProgressIndicator(value: progress / 100, minHeight: 3)
              : const SizedBox(height: 3),
        ),
      ),
      body: WebViewWidget(controller: web),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Войдите и откройте страницу, где видна нужная информация.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: choose,
                child: const Text('Читать эту страницу'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
