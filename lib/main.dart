import 'dart:async';
import 'package:flutter/material.dart';
import 'local_backend/db_manager.dart';
import 'local_backend/api_router.dart';
import 'screens/login_screen.dart';
import 'services/app_clock_service.dart';
import 'services/offline_map_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Initialize local SQLite database and background 24h confirmation timer
  await LocalDatabaseManager.instance.getDatabase();
  LocalBackendRouter.instance.startAutoConfirmTimer();
  // Automatically initialize preloaded Punjab offline MBTiles in app-private storage
  unawaited(OfflineMapService.instance.ensureInitialized());
  // Initialize and keep shared App Date & Time synchronized
  unawaited(AppClockService.instance.fetchFromServer());
  AppClockService.instance.startAutoSync();
  runApp(const MyApp());
}


class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,

      // First screen when app starts
      home: const LoginScreen(),
    );
  }
}

// import 'package:flutter/material.dart';

// import 'screens/provider/provider_service_setup.dart';

// void main() {
//   runApp(const MyApp());
// }

// class MyApp extends StatelessWidget {
//   const MyApp({super.key});

//   @override
//   Widget build(BuildContext context) {
//     return MaterialApp(
//       debugShowCheckedModeBanner: false,

//       // First screen when app starts
//       home: const ProviderServiceSetup(),
//     );
//   }
// }

// import 'package:flutter/material.dart';

// import 'screens/login_screen.dart';

// void main() {
//   runApp(const DailyVisitorApp());
// }

// class DailyVisitorApp extends StatelessWidget {
//   const DailyVisitorApp({super.key});

//   @override
//   Widget build(BuildContext context) {
//     return MaterialApp(
//       debugShowCheckedModeBanner: false,

//       title: "Daily Visitor",

//       theme: ThemeData(
//         primaryColor: const Color(0xFF2196F3),
//         colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
//       ),

//       home: LoginScreen(),
//     );
//   }
// }
