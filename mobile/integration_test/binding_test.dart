import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:http/http.dart' as http;
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';

import '../test/family_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('原档案开通后由家长复核，孩子独立登录', (t) async {
    const token = String.fromEnvironment('YY_DEMO');
    final client = http.Client();
    addTearDown(client.close);
    final api = ApiClient(Transport(client));
    final choice = (await api.homeJoins(token)).choices.single;
    final issued = await api.startBinding(
      StartBinding(authorization: choice.authorization),
      token,
    );
    expect(
      (await api.previewBinding(CodeCheck(code: issued.code, nickname: "豆豆")))
          .name,
      contains('豆豆'),
    );
    const password = 'fictional-only-051';
    final item = await api.acceptBinding(
      AcceptBinding(
        ref: issued.ref,
        code: issued.code,
        password: password,
        challenge: '',
        sms: '',
        existing: false,
        consent: true,
      ),
    );
    FlutterSecureStorage.setMockInitialValues({
      'yangyang.development.session': token,
    });
    await t.pumpWidget(const ProviderScope(child: YangYangApp()));
    await t.pumpAndSettle();
    for (final label in [
      '进入秧秧',
      '孩子的档案',
      '为原档案绑定本人账号',
      '确认绑定 ${item.target}',
    ]) {
      await tapText(t, label);
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }
    expect(find.text('已绑定，沿用原档案'), findsOneWidget);
    final session = await api.childLogin(
      ChildLogin(
        publicId: item.target,
        password: password,
        device: Platform.isIOS ? 'ios' : 'android',
      ),
    );
    expect(session.profile.nickname, '豆豆');
    expect((await api.homeJoins(token)).choices, isEmpty);
    const phone = String.fromEnvironment('YY_PHONE');
    final sms = await api.sendCode(PhoneRequest(phone: phone));
    final result = await api.addChildPhone(
      AddChildPhone(
        challengeId: sms.challengeId,
        code: sms.developmentCode,
        password: password,
      ),
      session.token,
    );
    expect(result.status, 'bound');
    expect((await api.myProfile(session.token)).yangyangId, item.target);
    expect(
      (await api.childLogin(
        ChildLogin(
          publicId: item.target,
          password: password,
          device: Platform.isIOS ? 'ios' : 'android',
        ),
      )).profile.yangyangId,
      item.target,
    );
  });
}
