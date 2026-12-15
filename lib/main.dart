import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/database/database_helper.dart';
import 'features/chat/chat_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Top-level guards: no exception may take the app down silently.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };

  runZonedGuarded<Future<void>>(() async {
    try {
      await DatabaseHelper.instance.database;
    } catch (e) {
      // The chat still runs: every repository call is individually guarded
      // and answers fall back to built-in guidance.
      debugPrint('Database init failed, continuing degraded: $e');
    }
    runApp(const ProviderScope(child: MedicalAssistantApp()));
  }, (error, stack) {
    debugPrint('Uncaught zone error: $error\n$stack');
  });
}

class MedicalAssistantApp extends StatelessWidget {
  const MedicalAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'المساعد الطبي المحلي',
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.teal,
      ),
      locale: const Locale('ar'),
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: ChatPage(),
      ),
    );
  }
}
