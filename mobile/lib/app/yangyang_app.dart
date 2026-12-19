import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/startup/presentation/startup_screen.dart';

final _routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        pageBuilder: (_, state) => NoTransitionPage<void>(
          key: state.pageKey,
          child: const StartupScreen(),
        ),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

class YangYangApp extends ConsumerWidget {
  const YangYangApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return WidgetsApp.router(
      title: '秧秧',
      debugShowCheckedModeBanner: false,
      color: const Color(0xFF246749),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: const [GlobalWidgetsLocalizations.delegate],
      routerConfig: ref.watch(_routerProvider),
    );
  }
}
