import 'package:flutter/material.dart';

/// Step 1 placeholder entry point.
/// Step 6 replaces this with the real `OrbisApp` (design system + Riverpod 3 +
/// `RustLib.init()` + `initCore(...)`).
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OrbisBootstrapApp());
}

class OrbisBootstrapApp extends StatelessWidget {
  const OrbisBootstrapApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Orbis',
      debugShowCheckedModeBanner: false,
      home: const Scaffold(
        body: Center(child: Text('Orbis — High-Performance OpenList & WebDAV Client')),
      ),
    );
  }
}
