# 秧秧客户端

v0.1.4+7 支持注册、邀请伴侣、双方确认建家、为无账号的孩子建档和分开核对监护与代管名单。点「进入秧秧」可用虚构测试手机号注册或恢复登录。启用登录时需连接[本地身份服务](../server/README.md)。

`lib/main.dart` 创建 Riverpod 作用域，`lib/app` 管理路由，`lib/features/startup/presentation` 负责首屏。双端开发标识暂用 `io.github.zuohang1412.yangyang`，上架前核对归属与签名。

## 本地运行

在仓库根目录进入 `mobile`。使用开发盘的 Mac 可先在盘内启动 `Environment/yangyang`。其他电脑使用本机 SDK。首次下载依赖和构建工具需要网络。安装后的应用可离线启动。

```sh
cd mobile
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test tool integration_test
flutter analyze --no-pub
flutter test --no-pub
flutter devices
flutter run -d "模拟器标识"
```

将最后一行的占位符换成已启动的设备标识。可用 `flutter build apk --debug --no-pub` 和 Mac 上的 `flutter build ios --simulator --debug --no-pub` 单独构建。PR 运行仓库检查、Flutter 检查和 Android 构建。iOS 由 Mac 本地验证。

## v0.1.0 本地联调

启动服务后，iOS 模拟器直接连接本机，Android 模拟器先执行 `adb -s "模拟器标识" reverse tcp:18742 tcp:18742`。结束后执行同一路径的 `adb -s "模拟器标识" reverse --remove tcp:18742`。只在调试构建使用模拟服务。

1. 点「进入秧秧」，输入 `1000000` 开头的 11 位虚构测试号，点「获取验证码」。
2. 填入模拟验证码，首次注册填写昵称。核对秧秧 ID。返回首页再进入，确认会话可恢复。
3. 至少间隔 60 秒再在另一台模拟器验证同一号码，确认昵称和 ID 相同。退出此设备后重新进入应要求登录。
4. 在独立测试模拟器上可用 `flutter test integration_test/identity_test.dart -d "模拟器标识" --dart-define=YY_PHONE=10000000001` 验证。首次使用未注册的测试号，重复登录同一号码再加 `--dart-define=YY_RETURNING=true`。脚本会退出测试设备的既有模拟会话。

## v0.1.1 起邀请联调

1. 用同一个本地服务、两个不同的虚构号码注册。分别保留昵称和公开 ID。
2. 发送人在个人页点「小家与邀请」，输入对方的完整 ID，核对昵称、ID 和新建小家的说明。点「取消」应返回输入页且不会发送。重新核对后点「确认发送」。
3. 接收人在另一台模拟器进入「小家与邀请」，必要时点「刷新邀请」。双方分别看到「收到的邀请」和「发出的邀请」，只展示对方的昵称与公开 ID。此时双方仍未建家。
4. 在上一节的集成命令中添加 `--dart-define=YY_PARTNER_ID=对方完整ID`，可用新的测试组合验证发送、刷新与退出。这个选项会在本地服务留下待确认的邀请。

## v0.1.2 确认建家

1. 在收到邀请的模拟器点「查看邀请」。核对昵称、公开 ID 和新建说明。先选「暂不处理」，刷新后应仍为待确认，双方没有新增家庭。
2. 再点「查看邀请」和「接受并建家」。查看两位成员。发起人重新进入「小家与邀请」或刷新。两端的本人和伴侣标识应相反，昵称、公开 ID 和家庭应一致。其他账号看不到该家庭。
3. 已经接受后，用发送人测试号重跑集成命令，加上 `--dart-define=YY_RETURNING=true --dart-define=YY_FAMILY_PARTNER=对方完整ID`，检查成员、刷新和退出。此时不要再传发送邀请的 `YY_PARTNER_ID`。

## v0.1.3 未完成的邀请

- 用新的测试账号组合按前述流程发送。发起人只可撤回，受邀人可拒绝或查看并接受。先取消再确认，检查双方刷新后都看见相同的结果，旧邀请不可继续使用。已接受的结果显示在小家，其他结果显示在「已结束的邀请」。
- 本地模拟邀请从发送起有效 168 小时，按设备时区显示截止时间，以服务端实际操作时刻为准。可用服务端临时测试库的过期用例验证。不要修改系统时间。
- 在发送邀请的集成命令中加 `--dart-define=YY_WITHDRAW_AND_RESEND=true`，可验证取消、撤回与重新发起。另一端可拒绝第二份申请。两端重连后，若并发确认成功，用上一节的查家参数复测。若撤回成功，在本次先撤回、再拒绝的测试组合中可用 `--dart-define=YY_CHECK_WITHDRAWN=true` 搭配既有账号登录检查，省略发邀请和查家参数。

## v0.4.0 按孩子核对身份

按[服务端步骤](../server/README.md)为两个专用虚构账号生成测试档案。进入个人页的「孩子的档案」。第一人是暖暖的有效监护人、豆豆的主要代管人，第二人的角色正好相反。两端逐个核对「我」、昵称和确认资格。刷新后只保留当前仍能查看的档案。未授权账号进入应看到空状态。

第一位虚构用户取名「小禾」，用该测试号运行集成命令，附加 `--dart-define=YY_RETURNING=true --dart-define=YY_CHECK_CHILD_ROLES=true`。不用传伴侣相关参数。此页只读，核验信息来自本地测试库。

## v0.1.4 给无账号孩子建档

1. 用已建家但尚未添加孩子的两个虚构账号联调。按[服务端步骤](../server/README.md)为建档人准备单次测试同意。
2. 在「小家与邀请」选家庭，点「添加孩子」。先查看已有档案。确认为首次建档后点「核验建档同意」，填小名并选择本人是妈妈或爸爸。预览后确认。
3. 返回查看三位成员、两个账号。另一位家长刷新同一小家可以看到小名和已确认的亲子关系，但不能据此查看孩子的监护与代管名单。建档人可在「孩子的档案」核对主要代管身份。
4. 若两人同时建档，后提交的一方重新核对最新名单。已有孩子时返回小家，只有确为另一个孩子才选择「仍要新建」。不按小名自动合并。
5. 首次建档可用已注册的「小禾」运行集成命令，附加 `--dart-define=YY_RETURNING=true --dart-define=YY_ADD_CHILD=true`。脚本会在模拟库留下豆豆的档案，不能在同一家庭反复用作首次建档。应用构建号按实际交付顺序递增，编号按路线图保留。

## v0.0.1 验收记录

2026-12-19，Apple Silicon、Flutter 3.50.3 stable、Dart 3.14.3。所有运行均为调试构建，未使用真实资料。

| 平台 | 操作与结果 |
| --- | --- |
| Android 16 API 36，Pixel 6a 模拟器，JDK 17，Build Tools 36.0.0 | 开启飞行模式、关闭 Wi-Fi，核对系统无默认网络。在此状态下安装 APK 并冷启动，竖屏和横屏均显示名称、标语和插画，无登录和权限弹窗。APK 不含相册读取权限。Flutter 调试服务使用网络权限。 |
| iOS 26.2，iPhone 17 模拟器，Xcode 26.3 | 拒绝相册权限，用 `flutter run -d "模拟器标识" -t tool/offline_start.dart` 可复测应用层断网。该入口阻止 Dart 创建 HTTP 客户端与发起 TCP 连接，调用同一 `main()`。本次用该入口构建、安装并冷启动，核对日志和画面。随后用默认入口重新构建、安装并启动，均显示相同首屏。未断开 Mac 网络，原生网络和真机飞行模式未覆盖。 |
| 自动化 | Flutter 覆盖不创建 HTTP 客户端、等待后仍停留首屏、小屏双倍字号旋转、宽屏插画贴底。Xcode 的 RunnerTests 检查中文应用名称及相册权限声明。 |

本机 iOS SDK 构建号为 23C57，已安装的 26.2 模拟器运行时为 23C52。仅在 `xcrun simctl runtime match list` 确认相同组合、原本无自定义匹配且 Xcode 找不到目标时，临时执行以下第一条命令。验证结束后执行第二条恢复默认匹配。

```sh
xcrun simctl runtime match set iphoneos26.2 23C52 --sdkBuild 23C57
xcrun simctl runtime match set iphoneos26.2 --default --sdkBuild 23C57
```

真机、发布签名、上架和独立试用反馈另行核验。当前授权见[交接记录](../docs/HANDOFF.md)。
