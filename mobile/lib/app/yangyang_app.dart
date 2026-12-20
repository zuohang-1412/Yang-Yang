import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../api/client.g.dart';
import "../features/children/presentation/growth_screen.dart";
import '../features/children/presentation/home_join_screen.dart';
import '../features/care/presentation/care_screen.dart';
import '../features/children/presentation/child_registration_screen.dart';
import '../features/children/presentation/child_reviews_screen.dart';
import '../features/children/presentation/child_roles_screen.dart';
import '../features/children/presentation/guardian_reviews_screen.dart';
import '../features/children/presentation/parent_space.dart';
import '../features/family/presentation/invitations_screen.dart';
import '../features/family/presentation/relations_screen.dart';
import '../features/family/presentation/elder_invitation_screen.dart';
import '../features/identity/presentation/account_screen.dart';
import '../features/startup/presentation/demo_screen.dart';
import '../features/startup/presentation/startup_screen.dart';

final _routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    routes: [
      GoRoute(path: '/demo', builder: (_, _) => const DemoScreen()),
      GoRoute(path: "/growth", builder: (_, _) => const GrowthScreen()),
      GoRoute(path: '/home-joins', builder: (_, _) => const HomeJoinScreen()),
      GoRoute(
        path: '/',
        pageBuilder: (_, state) => NoTransitionPage<void>(
          key: state.pageKey,
          child: const StartupScreen(),
        ),
      ),
      GoRoute(
        path: '/invitations',
        builder: (_, _) => const InvitationsScreen(),
      ),
      GoRoute(
        path: '/family-relations',
        redirect: (context, state) =>
            state.extra is String ? null : '/invitations',
        builder: (_, state) =>
            RelationsScreen(familyId: state.extra! as String),
      ),
      GoRoute(
        path: '/invite-elder',
        redirect: (context, state) =>
            state.extra is ElderTarget ? null : '/invitations',
        builder: (_, state) =>
            ElderInvitationScreen(target: state.extra! as ElderTarget),
      ),
      GoRoute(
        path: '/register-child',
        redirect: (context, state) =>
            state.extra is FamilyOverview ? null : '/invitations',
        builder: (_, state) =>
            ChildRegistrationScreen(home: state.extra! as FamilyOverview),
      ),
      GoRoute(path: '/parents', builder: (_, _) => const ParentSpace()),
      GoRoute(
        path: '/start-family',
        builder: (_, _) => const ChildRegistrationScreen(home: null),
      ),
      GoRoute(path: '/care', builder: (_, _) => const CareScreen()),
      GoRoute(
        path: '/guardian-reviews',
        builder: (_, _) => const GuardianReviewsScreen(),
      ),
      GoRoute(
        path: '/child-reviews',
        builder: (_, _) => const ChildReviewsScreen(),
      ),
      GoRoute(path: '/children', builder: (_, _) => const ChildRolesScreen()),
      GoRoute(path: '/account', builder: (_, _) => const AccountScreen()),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

class YangYangApp extends ConsumerWidget {
  const YangYangApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp.router(
      title: '秧秧',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        scaffoldBackgroundColor: const Color(0xFFFFFBF1),
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF246749))
            .copyWith(
              primary: const Color(0xFF226747),
              onPrimary: const Color(0xFFFFFFFF),
              onSurface: const Color(0xFF203F31),
            ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(168, 52),
            textStyle: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        inputDecorationTheme: InputDecorationThemeData(
          filled: true,
          fillColor: const Color(0xFFFFFFFF),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      routerConfig: ref.watch(_routerProvider),
    );
  }
}
