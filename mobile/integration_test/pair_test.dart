import "dart:io";

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:http/http.dart' as http;
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'package:material_ui/material_ui.dart';

import '../test/family_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('生成配对码、核对接收人、受邀账号接受', (t) async {
    final client = http.Client();
    addTearDown(client.close);
    final api = ApiClient(Transport(client));
    Future<SignIn> login(int n) async {
      final c = await api.sendCode(PhoneRequest(phone: '1000000$n'));
      return api.verifyCode(
        VerifyRequest(
          challengeId: c.challengeId,
          code: c.developmentCode,
          nickname: '家人$n',
          device: Platform.operatingSystem,
        ),
      );
    }

    const n = int.fromEnvironment('YY_N');
    final a = await login(n), b = await login(n + 1);
    FlutterSecureStorage.setMockInitialValues({
      'yangyang.development.session': a.token,
    });
    await t.pumpWidget(const ProviderScope(child: YangYangApp()));
    await t.pumpAndSettle();
    for (final label in ['进入秧秧', '小家与邀请']) {
      await tapText(t, label);
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }
    Future<String> issue() async {
      await tapText(t, '生成配对码');
      await t.pump(const Duration(seconds: 1));
      return t
          .widget<SelectableText>(find.byKey(const ValueKey('pairCode')))
          .data!;
    }

    final old = await issue();
    await tapText(t, '撤回配对码');
    await t.pump(const Duration(seconds: 1));
    await tapText(t, '输入配对码');
    await t.enterText(find.byType(TextField).last, old);
    await tapText(t, '提交账号');
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('邀请凭据已过期'), findsOneWidget);
    final pairCode = await issue();
    expect(pairCode.length, 10);
    final claim = await api.faceCode(
      FaceAction(
        action: 'claim',
        relation: 'partner_new_home',
        code: pairCode,
        expected: '',
      ),
      b.token,
    );
    expect(claim.peer.single.yangyangId, a.profile.yangyangId);
    await tapText(t, '核对接收人');
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining(b.profile.yangyangId), findsOneWidget);
    await tapText(t, '确认是本人，发送伴侣邀请');
    await t.pump(const Duration(seconds: 1));
    final item = (await api.myInvitations(b.token)).items.single;
    expect(item.partner.yangyangId, a.profile.yangyangId);
    final home = await api.acceptPartner(
      InvitationAction(invitationId: item.invitationId),
      b.token,
    );
    expect(home.members.length, 2);
  });
}
