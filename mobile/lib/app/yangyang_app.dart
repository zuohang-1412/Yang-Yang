import '../features/diary.dart' show ForegroundHost;
import 'privacy.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../api/client.g.dart';
import 'design.dart';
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

final _backProvider = Provider((ref) => PrivacyBack());
final _routerProvider = Provider<GoRouter>((ref) {
  // 会话过期时重新创建账号页，避免复用栈底仍带有旧身份的首页。
  var check = 0;
  final router = GoRouter(
    initialLocation: '/account',
    routes: [
      GoRoute(path: '/demo', redirect: (_, _) => '/account'),
      GoRoute(path: "/growth", builder: (_, _) => const GrowthScreen()),
      GoRoute(path: '/home-joins', builder: (_, _) => const HomeJoinScreen()),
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
      GoRoute(
        path: '/care',
        builder: (_, state) => CareScreen(
          key: ValueKey(state.uri),
          family: state.uri.queryParameters['family'],
        ),
      ),
      GoRoute(
        path: '/guardian-reviews',
        builder: (_, _) => const GuardianReviewsScreen(),
      ),
      GoRoute(
        path: '/child-reviews',
        builder: (_, _) => const ChildReviewsScreen(),
      ),
      GoRoute(path: '/children', builder: (_, _) => const ChildRolesScreen()),
      GoRoute(path: '/', redirect: (_, _) => '/account?check=${++check}'),
      GoRoute(
        path: '/account',
        pageBuilder: (_, state) => NoTransitionPage<void>(
          key: state.pageKey,
          child: AccountScreen(
            key: ValueKey(state.uri.queryParameters['check']),
            showStartup: !state.uri.queryParameters.containsKey('check'),
          ),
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
    final router = ref.watch(_routerProvider);
    final back = ref.watch(_backProvider);
    return MaterialApp.router(
      title: '秧秧',
      builder: (context, child) => Privacy(
        back: back,
        reset: () {
          final nav = router.routerDelegate.navigatorKey.currentState;
          nav?.popUntil((route) => route.isFirst);
          router.go('/');
        },
        child: ForegroundHost(
          navigator: router.routerDelegate.navigatorKey,
          unlocked: () => !back.blocked,
          child: child!,
        ),
      ),
      debugShowCheckedModeBanner: false,
      theme: yangTheme(),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      routeInformationParser: router.routeInformationParser,
      routeInformationProvider: router.routeInformationProvider,
      routerDelegate: router.routerDelegate,
      backButtonDispatcher: back,
    );
  }
}
