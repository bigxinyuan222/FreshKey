import 'package:flutter/material.dart';

import 'services/ble_scanner.dart';
import 'ui/tag_list_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(TagScannerApp(scanner: BleScanner()));
}

class TagScannerApp extends StatelessWidget {
  const TagScannerApp({super.key, required this.scanner});

  final BleScanner scanner;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '标签寻物',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF16A3A3),
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF0B1116),
      ),
      home: TagListPage(scanner: scanner),
    );
  }
}
