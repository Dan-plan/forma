import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import 'app.dart';
import 'engine.dart';
import 'store.dart';

@pragma('vm:entry-point')
void background() {
  Workmanager().executeTask((task, data) async {
    WidgetsFlutterBinding.ensureInitialized();
    await Engine(await Store.open()).backgroundSync();
    return true;
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final engine = Engine(await Store.open());
  runApp(SvodkaApp(engine: engine));
  if (Platform.isAndroid) {
    await engine.pushApps();
    await Workmanager().initialize(background);
    await Workmanager().registerPeriodicTask(
      'sync',
      'sync',
      frequency: const Duration(minutes: 15), // чаще Android не разрешает
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
    );
  }
}
