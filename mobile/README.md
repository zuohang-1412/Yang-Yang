# 秧秧客户端

客户端支持逐人确认共同代管、让已有长辈逐个确认与多个孩子的关系、核对和沿用已有孩子档案、注册、邀请伴侣建家或独自为孩子建家、确认亲子关系、核对监护与代管名单、邀请长辈、查看家庭关系和授予或停止照护。启动时自动恢复会话，新用户用手机号、密码和昵称注册，已有账号用手机号和密码登录。启用登录时需连接[本地身份服务](../server/README.md)。

`lib/main.dart` 创建 Riverpod 作用域，`lib/app` 管理路由，`lib/features/startup/presentation` 负责首屏。双端开发标识暂用 `io.github.zuohang1412.yangyang`，上架前核对归属与签名。

## 启动与导航

- 冷启动时，品牌页只展示秧苗、名称和田野。展示期间并行核验会话，Flutter 首帧起约 500 毫秒后自动切换。有效会话进入首页，未登录或会话过期显示登录表单。登录页不提供示例家庭或模拟验证码。
- 登录、注册和恢复会话页面的背景延伸至屏幕底部，表单在安全区内滚动。没有全局浮动工具栏。切到后台时自动隐藏任务预览。未启用应用锁时，切回即可继续操作，无需手动解除遮挡。启用应用锁后需通过手机验证。
- 登录后点首页右上角头像，直接在「个人空间」切换应用锁。此开关由本机所有账号共用，默认关闭，启用或关闭都要通过本机验证。升级保留应用锁状态，忽略旧版简明首页、字号和对比度设置。所有账号使用标准首页，字号和高对比度跟随系统。
- 标准首页统计当前设备绑定作者今天的记录和今天到期的未完成私人待办，显示前三项待办、助手入口和最近两条记录的日期及对象。不会展示日记正文和草稿。点头像进入个人空间，查看 ID、换绑、管理档案或退出。本机记录模式的底栏可进入时光、写日记、待办和家人。待办与纪念日在日记页内也能直接切换。
- 账号记录模式的底栏为「首页 · 时光 · ＋ · 家人 · 我的」。点「＋」先选新建类型，关闭菜单保留原页面。十种类型统一打开全屏「新建记录」页，隐藏底栏和筛选栏。返回或切换类型前会确认是否放弃尚未保存的输入。时光默认显示今天的全部记录，点分类只切换下方内容。「待办」「纪念日」和「未来的信」共用时光的日期和搜索，分别按到期日、周年日期和拆信日查看。点「所有日期」可跨天查看。
- 时光里待办和纪念日详情的「修改记录」共用全屏「编辑记录」页和返回确认。编辑时固定原类型，复用新建表单。待办可一起改内容、时间和提醒。个人待办一次更新内容与时间，已接受的指派依次核对内容与时间的版本，仅改时间时不发送私密草稿。纪念日按原 ID 更新，删除前在详情确认。
- iOS 账号版从底部「＋」选择「纪念日」，或在分类列表点已有纪念日编辑。默认不提醒。选择当天或提前 1、3、7、30 天后，可修改本地提醒时间。保存时按需申请通知权限。旧数据未指定时刻的提醒保留原有前台检查，点「设置本机通知」选时并保存才能切换到定时通知。
- 会话核验受网络影响时，有本机作者绑定的设备仍可进入私人日记。记录页会独立核对绑定。未绑定设备需先联网登录。
- 主题、间距和通用组件在 `lib/app/design.dart`。小屋、助手、小禾头像和记录封面来自 [R1 原型](../docs/prototype.html) 的本地矢量插画，随客户端打包。原型中的规划能力仍以路线图验收为准。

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

## 手机号和密码联调

使用已升级至 `0042` 的[本地服务](../server/README.md)。调试默认访问 `http://127.0.0.1:18742`，iOS 模拟器直连，Android 先执行 `adb reverse tcp:18742 tcp:18742`。可用 `--dart-define=YY_API_ORIGIN=服务地址` 指定服务根地址。非调试构建必须显式指定 HTTPS 地址，否则无法登录。切换服务不会复用设备令牌。

1. 在「注册新账号」填写 11 位虚构手机号、两遍相同密码和昵称。点「注册并登录」，进入个人空间核对秧秧 ID。点 ID 旁的「复制」，粘贴后应只有当前账号的完整 ID。仍可长按选择。手机号只作登录名，暂不提供密码找回。
2. 退出后先输错密码，应停留在登录页。用正确密码登录，重启后核对昵称和 ID。老版模拟会话不会恢复，未设密码的测试账号需另行注册新账号。
3. 在独立测试模拟器运行 `flutter test integration_test/identity_test.dart -d "模拟器标识" --dart-define=YY_PHONE=13900000001`。使用未注册过的测试号，重复登录时追加 `--dart-define=YY_RETURNING=true`。脚本会退出测试设备上的原会话。
4. 无设备时可运行 `flutter test --no-pub test/password_live.dart --dart-define=YY_PHONE=13900000002`。测试使用内存代替设备安全存储，实际访问本地服务并创建账号。请使用隔离库和未注册的虚构号码。测试密码只在测试代码中使用。

## D02 孩子绑定本人手机号联调

1. 仅在隔离的本地测试库运行。服务端加载本机开发配置后设置 `YY_ENV=test` 和 `PGOPTIONS="-c search_path=yy_binding_test"`，使用预先创建的独立空 schema。在 server 目录运行 `python -m alembic upgrade head`、`python -m tests.seed_binding 7301 7302`，再用相同配置启动服务。每个四位编号准备一位家长、已核验的九岁孩子和一条原档案共读记录。
2. 在 mobile 目录运行 `flutter test integration_test/binding_test.dart -d 设备号 --dart-define=YY_FIXTURE=7301`。另一台模拟器使用 7302，并追加 `--dart-define=YY_OTHER_CHILD=7301` 检查跨设备登录。服务地址和 Android 端口转发同上。每次重新绑定请使用新编号。
3. 脚本在页面上核对错误密码、家长登录、从原档案绑定、空号拦截、监护人复核、孩子登录、重建应用后的会话恢复、秧秧 ID 和退出。复核前通过接口检查登录被拒绝。完成后核对原档案、代管人和共读记录仍然存在。

## iOS 双账号真机包

使用已签名的本地 USB 测试构建。打包前将原 Bundle ID 的显示名设为「秧秧 A」，并使用覆盖测试机的 Apple Development 通配描述文件。执行以下命令生成一对 IPA。传入设备号时会依次安装 B、A，并核对两者版本。

```sh
bash mobile/tool/ios_qa_pair.sh /path/to/Runner.app /path/to/output [device-id]
```

A 使用原 Bundle ID，可覆盖升级已有真机测试包。B 使用独立 Bundle ID，首次单独登录。两者使用同一个 USB 测试服务，各自保留登录和本机数据。先在 B 的「时光 → 家人分享」验证设备并开启接收，再由 A 分享一篇虚构日记。验证设备时在手机上输入本人密码。

## 首页和新建记录

首页展示今日待办和最近时光。「我的 → 日常」可打开运动计划和个人工具。「我的 → 首页设置」可调整常用入口。
点「＋」选择记录类型。在待办内容旁点「语音输入」，在支出金额旁点「票据识别」，在健康页点「常用记录」。从工具返回会保留正在编辑的草稿。

## 家人页入口

204.3 试用版沿用原家庭和权限。以下入口适用于新版「家人」页，早期各版本走查记录中的旧入口名称以此表为准。

| 任务 | 新入口 |
| --- | --- |
| 开始建家 | 无家庭时直接邀请伴侣、扫码或为孩子建家 |
| 向伴侣发新邀请、接收邀请码、查看历史 | 右上角「邀请」，亲子邀请可查看其他家庭发来的邀请 |
| 查看成员账号、关系图与称呼 | 点大人头像查看账号。「家庭关系」中切换关系图、成员列表和视角 |
| 添加孩子、邀请家长或长辈 | 「家庭管理 → 添加孩子」。点家人页的孩子头像可以直接展开对应孩子，收到邀请时点提示进入确认 |
| 名称、成员管理、伴侣关系和领证日 | 「家庭管理」，退出与记录放在末尾 |
| 解散仅剩本人的家庭 | 「家庭记录 → 小家名称 → 解散家庭」。核对家庭后再次确认，取消则保留 |
| 查看监护和代管、记成长或出生故事 | 「家庭管理 → 孩子的档案」，账号绑定和跨家庭沿用在页面底部 |
| 照护与内容权限 | 展开「照护与共享」，按记录查看内容权限。尚未建家时从「更多服务」打开可用功能 |

多家庭使用家庭编号区分同名小家，切换只改变当前浏览对象。账号可见的孩子档案和照护、共享信息仍按服务端返回的授权范围展示。

## v0.1.1 起邀请联调

1. 用同一个本地服务、两个不同的虚构号码注册。分别保留昵称和公开 ID。
2. 发送人在首页点「小家与邀请」，输入对方的完整 ID，核对昵称、ID 和新建小家的说明。点「取消」应返回输入页且不会发送。重新核对后点「确认发送」。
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

按[服务端步骤](../server/README.md)为两个专用虚构账号生成测试档案。进入首页的「孩子的档案」。第一人是暖暖的有效监护人、豆豆的主要代管人，第二人的角色正好相反。两端逐个核对「我」、昵称和确认资格。刷新后只保留当前仍能查看的档案。未授权账号进入应看到空状态。

第一位虚构用户取名「小禾」，用该测试号运行集成命令，附加 `--dart-define=YY_RETURNING=true --dart-define=YY_CHECK_CHILD_ROLES=true`。不用传伴侣相关参数。此页只读，核验信息来自本地测试库。

## v0.1.4 给无账号孩子建档

1. 用已建家但尚未添加孩子的两个虚构账号联调。本地服务开启[应用内确认](../server/README.md#应用内确认)，全程只用虚构资料。
2. 在「家人」选家庭，点「添加孩子」。填小名、选填出生日期，选择妈妈或爸爸，不勾选邀请。点「下一步」，核对资料和可见范围，主动勾选监护人同意后点「确认添加」。返回修改需重新勾选。
3. 返回查看三位成员、两个账号。另一位家长刷新同一小家可以看到小名和已确认的亲子关系，但不能据此查看孩子的监护与代管名单。建档人可在「孩子的档案」核对主要代管身份。
4. 若两人同时建档，后提交的一方重新核对最新名单。已有孩子时返回小家，只有确为另一个孩子才选择「仍要新建」。不按小名自动合并。
5. 首次建档可用已注册的「小禾」运行集成命令，附加 `--dart-define=YY_RETURNING=true --dart-define=YY_ADD_CHILD=true`。脚本会在模拟库留下豆豆的档案，不能在同一家庭反复用作首次建档。应用构建号按实际交付顺序递增，编号按路线图保留。

## v0.1.5 确认另一位家长

1. 小禾建档时可勾选「同时邀请另一位家长」，核对昵称、ID 和目标小家。默认不勾选。也可以在已有的豆豆卡片上选择「邀请另一位家长」。两种方式均只邀请确认亲子关系。
2. 阿远刷新「小家与邀请」，查看豆豆和发起人，选择「确认亲子关系」和「爸爸」。取消不产生新关系，点「仅确认亲子关系」后仍是三人、两个账号。此时先到「孩子的档案」核对尚无权限。
3. 按[服务端说明](../server/README.md)添加模拟监护资格。小禾刷新后点「邀请共同代管」，核对范围为基础资料。双方以监护人身份各确认一次，阿远还要以受邀人身份单独接受。顺序可交换。确认未齐时仍只有小禾代管。最后在「孩子的档案」查看主要代管和共同代管。
4. 小禾侧的模拟器集成测试在已有登录参数外增加 `--dart-define=YY_RETURNING=true`。已建档且未发亲子邀请时加 `--dart-define=YY_INVITE_PARENT=true`。完成第 2 步、准备好两份模拟资格后，第二次运行改用 `--dart-define=YY_INVITE_JOINT=true --dart-define=YY_APPROVE_JOINT=true`。每次都会改变本地测试状态。

## v0.1.6 按孩子邀请长辈

1. 用「小禾」登录已有豆豆的小家。另准备四个已注册的虚构账号。在豆豆下点「邀请长辈」，逐一选择姥姥、姥爷、爷爷、奶奶，输入各自完整的秧秧 ID。
2. 核对账号、目标小家、孩子和称呼，再点「发送长辈邀请」。改动 ID 或称呼后需要重新核对。发送后小家仍是三位成员、两个账号。可从发出的邀请撤回。
3. 四位长辈各用自己的账号打开「小家与邀请」。每个人都只看到发给本人的邀请，点「查看长辈邀请」核对关系和可见范围。取消不改变待确认状态，拒绝、撤回或过期后不能再加入。仅姥姥接受时，另三份仍待确认。
4. 在同一测试家庭复测发送端可在 iOS 集成命令加 `--dart-define=YY_RETURNING=true --dart-define=YY_ELDER_IDS=姥姥ID,姥爷ID,爷爷ID,奶奶ID`，将四个 ID 替换为模拟服务生成的不同编号。测试前该家庭有豆豆和两位家长。脚本不替长辈接受。仅姥姥接受后将四个 ID 的参数改为 `--dart-define=YY_CHECK_ELDER=true`，再次登录小禾账号检查四人三个账号和三份待确认。

## v0.1.7 长辈确认加入

1. 沿用上一版仅姥姥接受的家庭，姥姥重新登录后，在「小家与邀请」只看见家庭名、本人是豆豆的姥姥和邀请人。没有添加成员或管理孩子的入口。「孩子的档案」中没有可查看的名单。
2. 姥爷、爷爷、奶奶分别用自己的账号核对并加入。逐一退出再换人，检查每次都只看到自己的称呼。家长刷新时成员数依次为五、六、七，可登录账号数为四、五、六。
3. 四人全部加入后，以小禾的虚构账号执行集成测试，附加 `--dart-define=YY_RETURNING=true --dart-define=YY_CHECK_SEVEN=true`，核对六个已有账号与无账号的豆豆。确认四位长辈均未获得监护或代管身份。
4. 家庭中有多个孩子时，长辈在该家庭卡片上只看已确认的关系。未同意的邀请单独展示。基础成员身份不包含照护、账本和旧相册权限，相关读写还需在各功能落地时继续验收。

## v0.1.8 从不同视角看关系

1. 沿用上一版七人六账号的虚构小家。小禾进入「小家与邀请」里的「家庭关系」，默认显示本人的关系图。点「以小禾为中心」改选阿远，再选豆豆。小禾应依次为我、伴侣、妈妈，云姨应为妈妈、岳母、姥姥。登录人始终是小禾。
2. 切到「成员列表」，点云姨，填入个人备注「外婆」并保存。刷新后昵称仍是云姨，称呼仍是姥姥。回到图中可看到同一备注。重新进入此页后视角回到本人，备注保留。清空后保存可删除自己的备注。
3. 在另一台模拟器登录阿远，进入同一家，核对云姨在本人和豆豆视角下的称呼，两个视图均没有小禾的备注。长辈端沿用原来的受限卡片。
4. 小禾的集成测试附加 `--dart-define=YY_RETURNING=true --dart-define=YY_CHECK_RELATIONS=true`。该用例会改写虚构家庭中小禾对云姨的个人备注。使用 `flutter test test/kinship_test.dart test/family_relations_test.dart` 可独立复测称呼和视图切换。

## v0.1.9 单独授权照护

1. 继续使用七人家庭，云姨以本人的虚构账号打开「照护权限」。没有邀请时，加入家庭不提供任何样本。
2. 小禾进入「照护权限」，选择「为豆豆安排照护」，选云姨并核对 ID。默认仅查看。本轮选择睡眠、查看和代记、2 小时。核对预览再发出。联调可选择 1、2 或 4 小时，按预览时所在分钟起算，确认前检查具体截止时间。
3. 云姨刷新后核对孩子、范围和时间。接受前看不到示例。确认接受后查看示例并点「代记一次午睡」。双方核对对象为豆豆、记录人为云姨。仅查看的邀请没有代记按钮。
4. 可为小禾的集成用例附加 `--dart-define=YY_RETURNING=true --dart-define=YY_INVITE_CARE=true`。附加 `--dart-define=YY_WAIT_CARE=true` 时，用另一台模拟器在 4 分钟内完成第 3 步。测试使用一个没有其他待处理或生效照护邀请的小家。运行 `flutter test test/care_grants_test.dart` 单独复测预览、接受和操作范围。

## v0.1.10 停止照护

1. 使用上一版仍在有效期内的模拟午睡授权。云姨在一台模拟器查看示例并停留。小禾在另一台打开同一份照护，核对记录人。点「撤销照护」后先取消，再核对并确认撤销。待接受的邀请使用「撤回照护邀请」。
2. 对方无需重新登录。正常联网时，打开的照护页面在下次检查后显示撤销时间，收起原样本和代记入口。家庭成员数、云姨的亲属关系和小禾的个人备注保持不变。
3. 小禾集成测试可用 `--dart-define=YY_RETURNING=true --dart-define=YY_STOP_CARE=true`。使用上一版示例，家庭中只有这一份照护授权。每次复测完整撤销流程需要预先准备有效授权。
4. 运行 `flutter test test/stop_care_test.dart` 检查其他设备撤销和模拟断网补交。网络中断时可在当前页面选择「核对后补交」。原授权到期或失效时不补交，仍有效时复用原请求号。当前临时请求只保留到离开页面。

## v0.1.14 独自带娃也能建家

1. 准备两个没有管理小家的虚构账号，使用开启应用内确认的本地测试服务。从「邀请 → 亲子邀请」进入「为孩子建家」，选「暂不建档」，确认再次进入时仍可建家。
2. 输入小满，选妈妈，点「下一步」，勾选同意后确认添加。进入「查看我的小家」，核对两位成员、一个账号，没有伴侣。点击孩子旁的「邀请另一位家长」，输入另一账号的完整秧秧 ID，核对昵称并发送。
3. 另一台模拟器在「邀请 → 亲子邀请」刷新，核对孩子、发起人和本次邀请的范围。选「我是爸爸」，先取消，再确认亲子关系。在「孩子的档案」核对没有新增代管权。
4. 建家者刷新小家，核对三位成员、两个账号、同一个孩子，关系图没有伴侣连线。可用集成参数 `YY_RETURNING=true`、`YY_PHONE`、`YY_NICKNAME=知夏`、`YY_SOLO_PARENT`（另一位家长的虚构秧秧 ID）复测 iOS。发出邀请后需在四分钟内用另一端确认。

## v0.2.2 核对已有孩子

1. 用新的虚构家庭。两端进入「家人 → 添加孩子」，填写相同小名，各自选择亲子关系，停在预览页。
2. 一端确认后另一端再提交。后提交的一端应提示「成员名单已更新」，先查看「沿用档案 1」中的建档人和亲子关系，再确认沿用。回到小家应定位到原孩子，无重复档案，不自动确认亲子关系或赋予代管权限。
3. 第一位家长再次打开添加页，选择「添加另一个孩子」。先取消，核对名单没有变化。明确选择「为另一个孩子建档」，再创建同名的第二份档案。按[服务端说明](../server/README.md#核对已有孩子)补入两份同日生日样本。
4. 再次进入「添加孩子 → 核对两份档案」。查看两份的建档人和关系来源，取消核对后选「沿用档案 2」。核对当前查看的是第二份，家庭仍有两份孩子档案。三份及以上档案时先勾选两份。
5. iOS 集成测试可配置 `YY_PHONE`、`YY_NICKNAME=南乔`、`YY_RETURNING=true`、`YY_CHECK_PROFILES=true`、`YY_SCREEN_SECONDS=12` 和 `YY_TWIN_HOLD=80`。在 `FIRSTSAVED` 时让另一端提交并沿用。出现 `TWINSAVED` 后补入同生日样本。只操作预留的虚构家庭。第二份已有时从核对继续。

## v0.0.1 验收记录

2026-12-19，Apple Silicon、Flutter 3.50.3 stable、Dart 3.14.3。所有运行均为调试构建，未使用真实资料。

| 平台 | 操作与结果 |
| --- | --- |
| Android 16 API 36，Pixel 6a 模拟器，JDK 17，Build Tools 36.0.0 | 开启飞行模式、关闭 Wi-Fi，核对系统无默认网络。在此状态下安装 APK 并冷启动，竖屏和横屏均显示名称、标语和插画，无登录和权限弹窗。APK 不含相册读取权限。Flutter 调试服务使用网络权限。 |
| iOS 26.2，iPhone 17 模拟器，Xcode 26.3 | 拒绝相册权限，用 `flutter run -d "模拟器标识" -t tool/offline_start.dart` 可复测应用层断网。该入口阻止 Dart 创建 HTTP 客户端与发起 TCP 连接，调用同一 `main()`。本次用该入口构建、安装并冷启动，核对日志和画面。随后用默认入口重新构建、安装并启动，均显示相同首屏。未断开 Mac 网络，原生网络和真机飞行模式未覆盖。 |
| 自动化 | v0.0.1 当时验证等待后仍停留首屏。当前版本覆盖无会话时不创建 HTTP 客户端、自动进入、断网恢复、小屏双倍字号旋转和宽屏插画贴底。Xcode 的 RunnerTests 检查中文应用名称及相册权限声明。 |

本机 iOS SDK 构建号为 23C57，已安装的 26.2 模拟器运行时为 23C52。仅在 `xcrun simctl runtime match list` 确认相同组合、原本无自定义匹配且 Xcode 找不到目标时，临时执行以下第一条命令。验证结束后执行第二条恢复默认匹配。

```sh
xcrun simctl runtime match set iphoneos26.2 23C52 --sdkBuild 23C57
xcrun simctl runtime match set iphoneos26.2 --default --sdkBuild 23C57
```

## v0.2.3 一位家人关联多个孩子

1. 沿用上一节的同名孩子家庭。在档案 1 下邀请虚构账号安姨当姥姥。安姨接受后，由南乔单独邀请她为档案 1 代记两小时睡眠。安姨接受照护，代记一次模拟午睡。
2. 南乔在档案 2 下点「邀请长辈 → 选择安姨」。核对自动填入的秧秧 ID，选择姥姥，再核对身份后发送。核对本次发出的邀请显示档案 2。安姨先取消确认，只能看到原来的一条关系。再次打开并确认，核对两份邀请尾号。
3. 南乔刷新小家，人数保持五人三个账号。两份孩子档案各有一条姥姥关系。安姨打开「照护权限」只能看到原档案对应的授权和代记。南乔预览档案 2 的新照护邀请后返回，不应发出第二份授权。
4. iOS 集成测试可从第 2 步开始。两份孩子档案小名均设为 AnAn，按前文提供 `YY_PHONE`、`YY_NICKNAME=南乔`、`YY_RETURNING=true` 和 `YY_LINK_ELDER=true`。四分钟内在另一端确认第二份关系。核对邀请尾号只用于人工辨认。若仍有疑问，先取消再与邀请人核实。

## v0.4.1 逐人确认重大变更

1. 从 v0.1.14 的虚构家庭开始，知夏为小满建家，阿江确认亲子关系。按[服务端说明](../server/README.md#亲子确认和共同代管)为这份已确认的亲子邀请准备两份模拟监护资格。核对小满只有知夏一位主要代管人。
2. 知夏进入「小家与邀请 → 邀请共同代管」，发送后打开「孩子的档案 → 重大变更」。核对申请人、受邀人、孩子、范围、申请尾号及两位监护人的状态。点「我同意」后先取消，检查进度仍为 0 / 2。再确认同意，进度变成 1 / 2。
3. 阿江在「家长与孩子」接受代管邀请。此时双方查看「重大变更」，受邀人已接受，监护确认仍为 1 / 2。返回查看代管人，仍只有知夏。
4. 阿江在「重大变更」以监护人身份单独同意。知夏刷新待办并返回「孩子的档案」，核对阿江为共同代管人，知夏仍为主要代管人。
5. iOS 集成参数为 `YY_PHONE`、`YY_NICKNAME=知夏`、`YY_RETURNING=true`、`YY_GUARDIANS=true`。从第 2 步开始，另一端按第 3 步和第 4 步分别操作，每次等待上限为四分钟。模拟器不验证真实资格，主要代管权不随共同代管变更。

## v0.4.2 授权与复核

1. 用两个虚构账号星遥、云枫建立小家。星遥为小苗和豆豆分别建档，云枫分别确认亲子关系。按[模拟资格说明](../server/README.md#亲子确认和共同代管)逐个孩子准备两份监护资格。先让小苗的共同代管按上一节逐人确认生效，再发出豆豆的邀请，保留待确认状态。
2. 星遥进入「孩子的档案 → 授权与复核」，核对两个对象和作用范围。在豆豆的待办选择「联系不上必要参与人」，取消后确认未提交。再次操作并确认申请，原邀请应从「重大变更」中消失。
3. 按[本地模拟处理说明](../server/README.md#共同代管授权与复核)先模拟要求补正，再模拟未通过。星遥每步刷新后依次确认补正和申诉。展开「查看处理记录」，核对五步历史。小苗的授权仍有效。云枫登录只能看见豆豆的变更已暂停和小苗的授权，无法查看星遥的复核原因或历史。
4. 第 2 步开始的 iOS 集成参数为 `YY_PHONE`、`YY_NICKNAME=星遥`、`YY_RETURNING=true`、`YY_REVIEW_FLOW=true`。模拟审核工具每一步需在两分钟内推进。保留申诉中状态并重启服务，改用 `YY_CHECK_APPEAL=true` 替换 `YY_REVIEW_FLOW=true`，检查申请记录和另一份授权尾号。
5. 单独复测切换应用时的资格变化。在隔离测试库中准备一位不在家庭名单内、仅对豆豆具有监护资格的虚构用户，保留一份待确认的共同代管邀请。样本可参照 `server/tests/test_guardian_reviews.py` 的家庭外监护人用例。设置 `YY_PHONE`、`YY_NICKNAME`、`YY_RETURNING=true` 和 `YY_REVIEW_RESUME=true`。出现 `YY_SCREEN_REVIEWDIALOG` 时，将应用切至后台，仅在临时样本中将该资格改为 `suspended` 并递增版本，在 90 秒内回到应用。检查弹窗和孩子资料消失，原邀请仍待确认，没有新增表态或复核申请。也可手动在「重大变更」打开表态确认框并重复上述操作。
6. 另用只有一项有效共同代管的模拟监护人账号，设置 `YY_PHONE`、`YY_NICKNAME`、`YY_RETURNING=true` 和 `YY_WITHDRAW_JOINT=true`。先取消，再按授权尾号确认申请撤回。刷新后该项只出现在暂停名单中，不能重复申请。请勿使用真实监护资料。补正、人工处理和申诉均为开发期模拟。

真机、发布签名、上架和独立试用反馈另行核验。当前授权见[交接记录](../docs/HANDOFF.md)。

### v0.4.3 跨家邀请

在「孩子的档案 → 在另一个家沿用档案」处理。使用独立模拟服务和虚构样本，按上面的登录命令附加 --dart-define=YY_HOME_JOIN=manager 测试代管选择并投第一票，换另一名有效监护人以 guardian 投第二票。独立的有账号孩子以 self 核对本人邀请。三种模式均先取消再提交。样本准备见 server/tests/test_home_joins.py 的 setup_join，登录时使用被邀请账号当前的昵称。Android 先执行 adb reverse tcp:18742 tcp:18742。

### 跨家核对代管权

从「孩子的档案」进入「本家成长代记」。本地临时库按 server/tests/test_home_joins.py 的 test_shared_authority 准备至两家都有代管人的步骤。将两个虚构会话分别置于仓库外临时 JSON 的 YY_DEMO 字段。Android 执行 adb reverse tcp:18742 tcp:18742。两端分别执行 flutter test integration_test/growth_test.dart -d 设备号 --dart-define-from-file=临时文件路径。iOS 用原家，Android 用加入家，依次记录散步、共读。测试后销毁临时库和会话文件。

### 指定家庭管理员模拟器回归

在独立的本地测试 schema 中用 server/tests/test_admin.py 的 seed 建立虚构家庭，两个已确认的长辈按加入顺序排列。每个模拟器单独一组。在仓库外临时 JSON 中以 OWNER、ADMIN 分别传入第一位建家人和第一位加入的长辈的模拟会话。使用同一测试库启动本机服务，Android 先执行 adb reverse tcp:18742 tcp:18742。在 mobile 下串行运行：

```sh
flutter test --no-pub integration_test/admin_test.dart --dart-define-from-file="$LOCAL_FIXTURE" -d "$DEVICE"
```

脚本从名单页开始，用模拟安全存储切换账号。测试结束销毁临时会话、测试库和文件。仅用于隔离的调试构建。

## v0.5.7 伴侣配对

在「小家与邀请」生成配对码，保留页面。另一账号选择「输入配对码」，提交后核对伴侣资料。发起人点「核对接收人」，确认发送。对方刷新并接受。发错时在原页撤回配对码。头像沿用默认芽苗，请同时核对昵称和完整 ID。

本地服务启动后，Android 先执行 adb reverse tcp:18742 tcp:18742。两端依次运行 flutter test --no-pub integration_test/pair_test.dart -d 设备号 --dart-define=YY_N=四位数字，每次选择不同的虚构尾号和相邻尾号。发起人在界面操作，接收人由测试客户端模拟。

## 登录入口回归

`test/demo_test.dart` 核对登录页没有试用或模拟登录入口。准备好前述集成测试注册的账号后，用 `flutter test integration_test/recovery_test.dart -d 设备标识 --dart-define=YY_PHONE=虚构号码 --dart-define=YY_ID=对应秧秧ID` 检查错误密码被拒、正确密码恢复同一档案。

### 本人独立管理模拟器回归

每端使用不同虚构档案，已绑定的 15 岁本人和唯一有效监护人的模拟会话分别放入仓库外临时 JSON 的 KID 和 ADULT。启动本地服务，Android 执行 `adb reverse tcp:18742 tcp:18742`。串行运行 `flutter test integration_test/independent_test.dart -d 设备号 --dart-define-from-file=临时文件`，测试直接进入独立管理页，切换模拟会话核对申请、确认和结果。用后清除临时文件。

个人页「移交主要代管权」使用原主要代管人 A（兼监护人）、共同代管人 B、另一监护人 G、已绑定未成年本人 KID。仅在隔离环境用临时虚构会话运行 integration_test/primary_test.dart，每端独立建样本。Android 先用 adb reverse tcp:18742 tcp:18742 转发本地 API。勿提交或分发包含测试会话的构建。

### v0.5.15 同家更名复测

本地服务升级到 0028。以虚构身份建立默认名称的小家，将两位建家人的本地模拟会话以 A、B 放入仓库外的临时 JSON。依次在 Android 和 iOS 执行 `flutter test integration_test/family_name_test.dart -d 设备 --dart-define-from-file=临时文件`，第二次追加 `--dart-define=SECOND=true`。保持同一后端和同一家庭，每轮用新样本。用后删除临时文件。

### 私人日记按成员筛选的两次启动

在 mobile 目录用独立虚构样本和本地服务。两次启动共用同一安装，直接运行测试入口构建的调试包，勿在两次之间重新安装或再跑 flutter test。首次登录后换号，再用原密码返回。中断在删除前时，先确认样本是否已有未删除记录，避免重复写入。

Android 启动开发模拟器后执行以下命令。先从当前进程日志确认 MEMBER_OK cold=false 和 All tests passed，再撤转发并强停。第二次启动在新进程确认 MEMBER_OK cold=true 和 All tests passed。

```sh
app=io.github.zuohang1412.yangyang
yangyang --here flutter build apk --debug --no-pub -t integration_test/member_test.dart
yangyang --here adb install -r build/app/outputs/flutter-apk/app-debug.apk
yangyang --here adb reverse tcp:18742 tcp:18742
yangyang --here adb shell am start -n "$app/.MainActivity"
yangyang --here adb logcat -d --pid="$(yangyang --here adb shell pidof "$app")" -s flutter
# 首次通过后
yangyang --here adb reverse --remove tcp:18742
yangyang --here adb shell am force-stop "$app"
yangyang --here adb shell am start -n "$app/.MainActivity"
yangyang --here adb logcat -d --pid="$(yangyang --here adb shell pidof "$app")" -s flutter
```

iOS 使用默认设备集，将 DEVICE 设为已启动的目标模拟器。首次启动在终端保持运行，另开终端查看系统日志，按进程核对与 Android 相同的两个标记和通过结果。首次通过后停止本次本地 API，确认回环端口不可达。终止应用并确认旧进程退出，再直接启动，按新进程查日志。

```sh
app=io.github.zuohang1412.yangyang
yangyang --here flutter build ios --simulator --debug --no-pub -t integration_test/member_test.dart
yangyang --here xcrun simctl install "$DEVICE" build/ios/iphonesimulator/Runner.app
yangyang --here xcrun simctl launch --console "$DEVICE" "$app"
# 另一终端也设置 DEVICE 和 app，两次启动分别查日志
yangyang --here xcrun simctl spawn "$DEVICE" log show --last 3m --predicate 'process == "Runner" AND (eventMessage CONTAINS "MEMBER_OK" OR eventMessage CONTAINS "All tests passed")'
# 首次通过且已停止本地 API 后
yangyang --here xcrun simctl terminate "$DEVICE" "$app"
yangyang --here xcrun simctl launch "$DEVICE" "$app"
```

### 可见范围复测

沿用上节双端命令、保留安装和断网步骤，将两处 member_test.dart 换为 visibility_test.dart。使用独立的虚构号码组 139000096xx，仍查 MEMBER_OK 和 All tests passed。首次启动从私人日记选择记录对象，核对默认仅自己，再逐人勾选，保存后核对原选择与未发送。换号核对隔离，返回后停止服务或撤转发，离线重启核对原选择及旧记录，再删除本次记录。

### 纪念日复测

沿用按成员筛选的两次启动命令，将构建入口换为 integration_test/anniversary_test.dart，日志过滤 MEMBER_OK 换为 ANNIVERSARY_OK。每端用独立虚构号码组 139000094xx。首次从私人日记顶部打开纪念日，保存相识日和领证日，经本机模拟接口更改家庭个人备注并回读，再改昵称后重开面板核对两项日期与天数，再切换账号并返回。保留安装，Android 撤转发、iOS 停本机服务后分别重启应用，确认新进程 cold=true 和 All tests passed。重复首次测试请使用新样本，避免旧昵称和重发间隔干扰。

### 创建待办复测

沿用按成员筛选的构建、安装与日志命令，入口换成 integration_test/todo_test.dart，标记换成 TODO_OK。每端用新的虚构号码组 139000093xx。首次从私人日记顶栏打开待办，输入周末去看海，连续触发保存回调两次，核对仅一条未指派，换号为空再换回。按前述步骤撤 Android 转发或停 iOS 本地 API，保持安装，连续两次终止并重新启动。第一次离线回读并实际点击「保存待办」新增离线买水，第二次核对两条均未指派。核对三个不同进程 cold=false、true、true 及 All tests passed。

### 指派负责人复测

沿用按成员筛选的保留安装命令，两端入口均换为 integration_test/assign_test.dart，日志查 ASSIGN_OK 和 All tests passed。用新的 139000092xx 虚构号码组，串行构建。首次从私人日记打开待办，保存草稿后用阿远独立会话核对空收件箱。开启本次同步，明确选择家庭成员发送，核对待确认、对方接受后刷新、反向收到取件并点击接受。关闭同步再留买水草稿。撤 Android 转发或停 iOS 本机 API，保留安装终止重启，核对 cold=true 时草稿仍在、原申请待联网核对且不能离线接受。

### v0.7.9 到期时间复测

沿用上节 assign_test.dart 串行构建和安装，两端分别用新的虚构 139000091xx 号码组和独立本机会话。首次从私人日记打开待办，设 2030 年期限并发送，接收人核对同一时刻后接受。作者改到 2020 年，核对逾期和对方回读。保留安装，Android 撤转发、iOS 停本机 API 后分别终止并重启两次。第一次离线给买水草稿设 2031 年期限，第二次读回。核对 ASSIGN_OK、OFFLINE_SAVED、OFFLINE_RESTORED 以及三次 All tests passed。Android 每次通过后等 15 秒再终止。重复全流程前更换样本。时钟测试可在 mobile 运行 `TZ=America/New_York yangyang --here flutter test --no-pub test/due_test.dart test/assignment_test.dart`。

### v0.7.10 完成待办复测

沿用按成员筛选的保留安装命令，入口换成 integration_test/assign_test.dart。使用新虚构 139000090xx 样本和本机迁移 0035 的 API。依次构建 Android、iOS，首次从私人日记进入，接受指派并改期后，分别以发起人、接手人勾选看海和取件，核对另一会话的完成时间与已完成区。关闭同步后保存买水草稿。撤 Android 转发或停 iOS 本机 API，保留安装重启，给买水设期并勾选，再重启核对两项本人完成和原期限。检查三次 ASSIGN_OK 和 All tests passed，以及 OFFLINE_SAVED、OFFLINE_RESTORED。Android 各轮等 15 秒再终止。接收方的远端待办只在本次授权同步中展示。

### v0.7.11 撤销完成复测

沿用上一节的 assign_test.dart 和保留安装步骤，本机 API 迁移到 0036，双端各用独立的 139000089xx 虚构号码。先 Android 后 iOS。首次从私人日记进入待办，双方接受指派后，分别以发起人和接手人完成、撤销、再次完成看海和取件。关闭同步，保存买水草稿。撤 Android 转发或停止 iOS 本机 API，终止再启动，离线给买水设期限、完成、撤销、再次完成。再次终止重启，核对原期限、两项本人完成和一条本机撤销历史。三次均查 ASSIGN_OK、All tests passed，后两次查 OFFLINE_SAVED 和 OFFLINE_RESTORED。Android 每轮通过后等 15 秒再终止。重复整套验证需更换样本和标记。

### v0.7.12 修改待办内容复测

沿用 v0.7.11 的 assign_test.dart 三次启动流程，独立虚构号码组 139000088xx，标记 test.712a。待确认时把看海改为西门约会，只存本人草稿，对方仍读到原申请。接受、改期、完成和撤销再完成后，发起人确认提交西门地点，对方核对时间和历史。另一请求先改为东门，本机北门修改冲突，刷新后核对东门与私密草稿。撤转发或停本机 API 后保留安装，离线修改已完成的买水草稿，再重启核对南门、原期限、历史和北门私密草稿。重复整套流程须换样本和标记。

### v0.7.13 删除待办复测

按「按成员筛选」一节的保留安装流程，以 integration_test/assign_test.dart 为入口，API 迁移至 0037。仅本地虚构 139000087xx、标记 test.713b，重复整套须同时更换两者。用 yangyang --here 在开发盘串行构建，Android API 36 先跑，iOS 26.2 用默认设备集。每端首次从私人日记进入，完成指派、改期、完成、撤销及地点冲突，取消再确认删除东门约会，核对对方剩取件，日记和北门私密草稿不变。关闭同步保存离线买水。撤 Android 转发或停 iOS API 后终止进程，保留安装再启动，改期、完成、撤销再完成、改成南门买水，取消再确认删除。第三次离线启动展开回收站，核对两项和期限、原日记与草稿。每次检查 ASSIGN_OK 和 All tests passed，后两轮检查 OFFLINE_SAVED 和 OFFLINE_RESTORED。Android 每轮通过后等至少 15 秒再终止。

### 创建备份的入口和冷启动复核

隔离服务使用临时 schema 0049。先按本页本地联调步骤分别运行 `integration_test/create_backup_test.dart`。用同一安装验证冷启动时，按成员筛选章节的构建、安装和强停命令，将入口改成 `integration_test/backup_cold_test.dart`，构建额外传入 `--dart-define=BACKUP_COLD_RUN=本轮唯一编号`。每端只安装一次。第一轮联网后强停，撤销 Android 转发或停止 iOS 本地入口，保持目标数据库和隔离服务密钥。第二轮离线验证旧日记并新增，第三轮再次强停离线验证两条，第四轮重连同一目标核对先前清单编号。每轮比较新进程号和 All tests passed，依次检查 BACKUP_COLD_ONLINE_OK、BACKUP_COLD_OFFLINE_OK、BACKUP_COLD_SECOND_OK、BACKUP_COLD_RECONNECTED_OK。仅限虚构数据，冷启动夹具不保存密钥，不用作恢复验收。

#### 大视频容量与内存复测

1. 使用新的临时测试 schema 和 18742 隔离服务。从 server 运行 `yangyang --here .venv/bin/python backup_fixture.py`。仅在 127.0.0.1:18744 暂存并提供一份虚构 H.264 视频。逐帧解码检查后，用不足 1 MiB 的 MP4 空闲区补齐至 50 MiB。Android 模拟器另转发 18744 至 18744。
2. 在 mobile 用本页保留安装命令构建 `integration_test/backup_memory_test.dart`，添加 `--dart-define=BACKUP_MEMORY_PAIR=本轮唯一编号`。首次启动等待 BACKUP_FIXTURE_READY 和测试通过。两次导入同一视频，保存为两个独立记录。强停后不重装，重新启动，等待 BACKUP_RSS、BACKUP_REJECT 和测试通过。测完关闭样片服务，撤销专用转发。
3. 首次导入与备份分进程测量，避免导入阶段堆高水位掩盖打包开销。每 50 ms 及发送请求前采样进程 RSS。第二次启动先只选一条，再选两条。检查第二次预检没有新增视频读取，重新核对两个原件及此前副本的编号、摘要和完整解密。RSS 包括模拟器调试运行时，采样可能错过短时峰值。该项不覆盖真机、生产服务或异机验收。

### v0.11.1 轮流分担家务

使用 0057 独立空测试 schema 和本机回环服务。按保留安装的双端调试步骤，入口换成 integration_test/chores_test.dart。先构建并启动 Android，取本次虚构 HE_ID，构建 iOS 时传入 --dart-define=HE_ID=该编号。两端 YY_API_ORIGIN 与 adb reverse 端口一致。iOS 启动后建立测试邀请。此后不卸载，交替终止并启动 Android、iOS 各三次，依次核对 send、accept、finish、rotate、reverse、check 和 All tests passed。每次冷启都在传输层注入离线，再点重新连接。两端比较首轮编号、完成时间和总项数，最后应有两轮。每组使用新设备数据和空 schema，不在日常账号上运行。

### v0.11.2 登记家庭消费

在全新隔离服务与测试设备运行 integration_test/expenses_test.dart。Android 小禾创建虚构家庭并登记车票，保留安装强停重开核对丢回执。再由 iOS 阿远登记双人拆单，保留安装强停重开补交。两端均从「待办」进入，网络故障由测试传输层注入。详见[验收](../docs/review.md#v0112-登记家庭消费)。

### v0.11.3 关联分次退款

在隔离的 0059 服务上使用 integration_test/refunds_test.dart。全新测试安装，先 Android 再 iOS，分别等待 REFUND pending 和测试通过。保留安装，先终止并重启 iOS，再终止并重启 Android。两端均需出现 REFUND verified 和测试通过。模拟断网与丢回执由传输层注入，两个进程实际重启。使用同一回环服务端口并为 Android 设置反向转发。

### v0.11.4 核对疑似重复

在全新的临时 0060 回环服务上为 Android 反向转发 18742。使用只读 Android 和默认设备集的临时 iPhone。每台连续运行两次 `flutter test --no-pub --no-uninstall -d 设备标识 integration_test/duplicates_test.dart`，首次 REVIEW pending 后终止进程，重新运行应见 REVIEW verified。保留安装以恢复安全存储。每端独立虚构家庭，API 预置对方原单，当前用户从待办入口记账并核对。Android 注入回执丢失，iOS 注入提交前断网。

## v0.11.5 AA 分摊

在隔离模拟服务和空白模拟器安装 integration_test/splits_test.dart 调试包。Android 按金额、iOS 按份数，均先试比例。看到 SPLIT pending 后保留安装，结束进程并重开，检查 SPLIT verified 和测试结果。账本夹具经接口建立，离线和丢回执由传输层注入。

## v0.11.6 结清垫款

在全新临时 0062 服务、空白只读 Android 和默认设备集临时 iPhone 运行 `flutter test --no-pub --no-uninstall -d 设备标识 integration_test/settlement_test.dart`。Android 反向转发 18742。按 Android、Android、iOS、iOS、Android、iOS、Android 顺序，轮间终止进程并保留安装。两端共用虚构家庭。账号、原单、分摊和最后的全退由 API 预置，断网和丢回执由传输层注入。还款、收款、重试、全退差额核对均从待办进入。末轮检查 reversal settled。

## v0.11.7 查看分类预算

在独立临时数据库和空测试设备运行 `flutter test integration_test/budget_test.dart -d <模拟器>`。测试账号由脚本建立。iOS 保留钥匙串时追加 `--dart-define=VERIFY_RESTART=true` 冷启复查已确认的提醒及收货结果。可在首次运行用 `--dart-define=STOP_AFTER_LOSS=true` 停在已提交但未收到回执的状态，保留设备存储后按原命令重试。服务地址仅限本地测试。

## v0.11.8 调拨预算

在新建的隔离模拟环境运行 `flutter test integration_test/budget_test.dart --dart-define=TRANSFER=true -d <模拟器>`。通过 YY_API_ORIGIN 指定本机模拟服务。追加 `--dart-define=STOP_TRANSFER=true` 在全部调出且注入丢回执后停止。保留原设备、应用存储和服务，第二次启动换为 `--dart-define=RESUME_TRANSFER=true`，核对重试、刷新后的零元额度及家庭合计。不同平台使用不同虚构家庭。

## v0.11.9 代购核对

使用空测试设备、YY_ENV=test 和独立 PostgreSQL 临时 schema（名称以 yy145_ 开头，PGOPTIONS 只指定该 schema）。在 server 目录升级至 0064，运行 python expense_fixture.py android 或 ios。脚本通过本地接口预置伴侣和两张原单，直接插入两位同名家人的成员关系。启动同一测试环境的回环服务，Android 反向转发本机端口。

在 mobile 运行 `flutter test --no-pub --no-uninstall -d 设备标识 --dart-define=YY_API_ORIGIN=http://127.0.0.1:19145 integration_test/expense_sharing_test.dart`。首轮核对两人、授权、前台撤回、断网清除和遮挡。保留安装，结束进程后追加 `--dart-define=COLD=true --dart-define=SWITCH=true`。看到 READY_FOR_SWITCH 后进入系统最近任务，查看预览，另在 server 执行 `python expense_fixture.py android revoke`（iOS 用 ios），返回应用，检查冷启、后台撤回、再次授权、手动撤回与解除关系。再次运行需全新测试家庭。

## M09 v2.2.0 按位置找物品

使用空模拟器和独立测试 schema 的本地服务。Android 先反向转发本机端口。用 flutter build apk --debug 或 flutter build ios --simulator --debug，加上 `-t integration_test/inventory_test.dart --dart-define=YY_API_ORIGIN=http://127.0.0.1:18746`。仅安装一次，启动后核对 ITEM_MASKED_READY 和测试通过，切换应用核验系统预览。结束进程后保留数据重新启动，核对 ITEM_COLD_SWITCH_OK 和测试通过。虚构 PNG 由照片通道注入，模拟离线后从重新连接、待办进入，换号使用测试仓库登录。不要在有个人数据的设备上运行。

## v0.11.11 分批入库

沿用上节双启动脚本，本次端口用 18747。首次从待办登记冷藏上层酸奶两盒，追加一盒，核对各批日期、价格及合计。下层未分批五盒，连续追加两笔相同资料和一笔不同资料，核对八盒与三条批次。保留同一安装重启后查上层，两批仍在。并发同编号重试与升级另见 inventory_test 和 diary_test 单元测试。

## v0.11.12 记录消耗

沿用 v2.2.0 的双启动步骤，端口 18748。首次核对上层两批三盒，在测试传输层模拟断网，选旧批后收起、切换遮挡、再展开取消，重新选择并确认。两批各余一盒。冷启后核对流水和余量。另运行 `flutter test test/inventory_test.dart test/diary_test.dart` 核对回执丢失后同编号重放、并发、上限与旧库。

## v0.11.13 记录丢弃

在隔离测试服务上连续运行两次 flutter test --no-uninstall integration_test/inventory_test.dart，同一安装保留数据。第一次经待办领用并丢弃旧批，第二次复核冷启、遮挡和换号。前后核对隔离库 expenses 行数。test/diary_test.dart 验证旧库，test/inventory_test.dart 覆盖重放、并发和计损。

## v0.11.14 低库存补货

从待办的物品详情设置下限，开启本次指派同步后可预览并邀请家人。仅在同一邀请内合并，关闭提醒不取消采购。新旧客户端与 0065 服务端需配套升级。

隔离测试使用 integration_test/purchase_test.dart，保留安装依次启动 Android 发送、iOS 接受并离线勾选、Android 离线勾选、Android 冷启补交、iOS 冷启补交。虚构家人由 Android 建立，iOS 登录为第二设备，补交前须在测试环境预置其受信状态。离线由测试传输层模拟。

## v0.11.15 收货关联付款

使用全新临时 0066 schema、本地模拟服务、只读 Android 和默认设备集临时 iPhone。为 Android 反向转发 18742。串行运行 `yangyang --here flutter test --no-pub --no-uninstall -d 设备标识 integration_test/receipt_test.dart`。保留安装，每轮结束终止进程。顺序为 Android 记账、Android 邀请、iOS 接受并登记一瓶、Android 标记已购、iOS 确认并丢预留回执、iOS 继续并丢完成回执、iOS 复核、Android 复核。第三轮后仅在隔离测试库预置第二设备受信。虚构账号、建家、输入和回执中断由测试驱动。最终核对原单、预算、双方各自的库存和换号隔离。

附加走查在同一测试入口加入 `--dart-define=RECEIPT_CASE=1`，每次新样本换一个正整数。仅在隔离模拟器执行，会退出当前测试账号。两端各自建立新的虚构家庭，接口预置重连后的两侧勾选、同操作号的两张原单和本机一瓶库存。Android 在账本确认同一笔后选择发起人的两瓶记录。iOS 选择两次购买，分别确认两瓶和三瓶的记录。此分支不模拟离线传输。

## v0.11.16 核算耐用品成本

用全新虚构测试环境与隔离的本机 0066 服务，Android 转发 18742。仅在空白模拟器上开始。分别在 mobile 目录串行执行两轮 `yangyang --here flutter test --no-pub --no-uninstall -d 设备标识 integration_test/durable_test.dart`。首轮从待办登记相机并保存，结束进程并保留安装。第二轮核对累计值、库存与换号隔离。两轮分别检查 DURABLE_OK cold=false 和 cold=true。运行 test/inventory_test.dart 和 test/diary_test.dart 复核旧库、批次来源、分币及事务边界。

## v0.11.17 汇总补货建议

在隔离的虚构账号服务上运行两次 `flutter test --no-uninstall -d <模拟器> integration_test/restock_summary_test.dart`，保留同一安装和服务数据。非默认端口需用 `--dart-define=YY_API_ORIGIN=http://127.0.0.1:端口`，Android 另设端口转发。首轮准备库存并邀请，次轮冷启读回、关闭提醒、补足库存和换号。两轮分别检查 `RESTOCK_OK cold=false` 和 `RESTOCK_OK cold=true`，重复整组需新测试环境。

## v0.11.18 把建议交给采购人

在同一个独立 0066 模拟服务和两台空白模拟器上串行运行四轮，Android 转发本机端口。使用同一个从未使用的九位虚构手机号前缀，首轮准备两位成员，勿接真实服务。Android 运行第 0 轮，iOS 运行第 1 轮，再在原 Android 保留安装运行第 2、3 轮。检查各轮 HANDOFF_OK。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18818 --dart-define=PAIR=139001497 --dart-define=ROUND="$ROUND" integration_test/restock_handoff_test.dart
```

第 0 轮检查本人完成、预览取消、接收人资格复核、撤回和丢回执。第 1 轮由另一账号接受。后两轮分别核对发起端尚未同步接受结果和已经同步接受结果的冷启状态，最后换号。测试驱动会切换虚构账号，注入本机库存和部分传输结果。

## v0.11.19 核对共同账与未完事项

在开发盘独立工作树的 mobile 下，使用同一隔离的 0067 回环服务，Android 转发 18819，iOS 使用默认设备集中的临时模拟器。设 PAIR 为未使用的九位虚构手机号前缀。串行运行第 0 至 3 轮，偶数轮选同一 Android，奇数轮选同一 iOS，保留各自安装。每轮检查 REVIEW_OK 和测试退出状态。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18819 --dart-define=PAIR="$PAIR" --dart-define=ROUND="$ROUND" integration_test/shared_review_test.dart
```

第 0 轮准备家庭与指派、登记本人课次并发出交接。第 1 轮用另一账号分别处理自己的安排和对方转来的安排，拒绝后由驱动重新发起，验证旧接受请求失效。后两轮冷启回读、断网刷新、恢复并换号。建家、记账分摊、初始指派、解除、重邀和账号切换用测试接口，断网和丢回执由传输层注入。

## v0.11.20 自愿购买固定云容量

本地回环服务使用独立临时 schema 升至 0068。Android 先反向转发 18762，iOS 使用默认设备集。每端用全新虚构账号先跑 COLD=false，再保留安装跑 COLD=true。复跑需新 schema 或换号，旧账号重新登录的新会话需先通过设备信任核验。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18762 --dart-define=COLD="$COLD" integration_test/capacity_test.dart
```

测试接口注册，启动离线与提交成功后丢回执由驱动注入。界面重新连接、打开提醒与免打扰和免费额度、取消、确认、重新启动后查单与用量读回走实际应用。确认前不写订单，丢回执后不自动重试。

## v0.11.21 分配家庭共享空间

在一次性 schema 创建禾甲、禾乙、禾丙（虚构号码 13900148990 至 13900148992，使用 accounts.dart 的测试口令），注入同家三条成年成员关系，预置信任测试登录会话。只启动回环服务，Android 反向转发同端口。按 0 至 4 顺序串行运行，偶数 Android，奇数 iOS，保留同一安装与库。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18761 --dart-define=POOL_PHASE="$PHASE" integration_test/pool_test.dart
```

依次由禾甲模拟购买并设限、禾乙接受并通过接口试存、禾甲冷启核对余额与导出隔离、禾乙冷启退出后导出、Android 换禾丙拒绝。通过驱动登录和断网，重新连接后经提醒与免打扰、免费额度进入共享面板。

## v0.11.22 转移付费人

沿用上一版三个虚构账号和注入的可信登录，本次仅禾甲、禾乙同家。独立 schema 的服务监听回环 18762，Android 反向转发该端口。测试驱动先离线启动，重新连接后点进免费额度。保留安装串行执行 0、2、1、3、5、4，其中 1 和 3 用 iOS。仅测试服务覆盖 capacity.clock，模拟起点 2026-12-24 05:00 UTC，阶段 2 前改为起点加 32 天，阶段 3 前改为加 33 天。设备时钟不变。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18762 --dart-define=BILL_PHASE="$PHASE" integration_test/billing_test.dart
```

0、2 购买后驱动重放同单，2 发出交接并经接口试存。1 接受共享和交接，驱动丢弃接手响应后刷新。3 核对责任、余量及导出隔离后退出共享，5 原账号核对和导出，4 换第三账号核对隔离。

## v0.11.23 退订或退出家庭

沿用 billing_test.dart，另传 `--dart-define=EXIT_CASE=true`，使用独立回环端口 18764 和 test schema。虚构账号 13900148980 至 13900148982，按序为禾甲、禾乙、禾丙。测试服务注入甲乙同家、可信设备和账单时间。设备时钟和 PostgreSQL 失权触发器不改。模拟起点 2026-10-24 05:00 UTC，阶段 2 前加 32 天，阶段 3 前改为起点加 33 天。务必使模拟交接生效日在数据库记录退家之前。

保留测试安装串行运行，下列编号为 BILL_PHASE。驱动调用登录、样本上传、旧订单重放和越权导出接口，界面执行退订、交接与退家。每阶段重新启动应用。

| 阶段 | 模拟器 | 验证目标 |
| --- | --- | --- |
| 0、2 | Android | 月付超额预览、取消和退订，到期查 5 GB，改年付、共享设限并发起交接 |
| 1、3 | iOS | 接受共享和付费，模拟掉回执，刷新和冷启核对生效，拒绝读取甲的文件，试存乙的文件 |
| 10 | iOS | 家人页退家，返回、导出失败、读回重试、掉回执后刷新、查 5 GB 和原件 |
| 5、6 | Android | 核对交接和退订。退家时模拟清单变化，重新预览后确认，保留独立订单 |
| 8、9 | Android、iOS | 冷启进入家庭管理，驱动断网后读取本人本机副本并逐字比较 |
| 4、7 | Android、iOS | 切换禾丙，同入口断网查不到甲乙副本 |

以上只验证本地模拟账单和虚构文件，不能推断真机、异机备份或真实扣费结果。

## v0.11.24 处理降级后的超额副本

使用全新测试安装、独立的测试数据库配置与本机回环。服务端在 server 目录用测试环境运行 `python -m tests.overflow_fixture`，仅适用于 YY_ENV=test，创建随机 test schema。不要运行默认库迁移。Android 用 adb reverse 转发 tcp:18765，iOS 用默认设备集。移动端在 mobile 目录串行执行，设备编号取实际模拟器。

```sh
yangyang --here flutter test --no-pub -d "$DEVICE" --dart-define=OVER_QUOTA=true --dart-define=YY_API_ORIGIN=http://127.0.0.1:18765 integration_test/billing_test.dart
```

每端只在新 schema 中跑一次，虚构账号分别以 8960 和 8961 结尾。驱动注册账号、写样本、重放订单、推进模拟账单和注入一次导出中断。起点为 2026-10-24 05:00 UTC，第 31、120、122 天偏移对应降级开始、最后一天和截止后一天。实际点击购买和退订，再次进入免费额度页，先查顶部提示，再看清单、确认提醒、重试导出并隔离。停止服务请正常退出以清理 schema，移除转发与测试安装。没有真机、异机备份或外部推送结论。

## v0.11.25 停服前带走资料

在独立测试配置中设置 YY_ENV=test，在 server 目录运行 `python -m tests.exit_fixture`。只在回环 18765 使用随机 test schema 和内存中转，停止服务即丢弃。Android 只读实例使用 adb reverse，iOS 在默认设备集新建临时模拟器。用两端全新测试安装，按以下顺序串行运行。切换模式保留安装和会话。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18765 --dart-define=MODE="$MODE" integration_test/service_exit_test.dart
```

1. Android 先 start，再 resume。驱动注册虚构账号、注入本机日记、缺失照片、隔离云样本、家庭授权和查看样本。实际点击提醒与免打扰 → 免费额度 → 迁出个人资料。第二项响应返回后驱动丢弃。重启同一安装再迁出，两包分别复核并保存，首项不再下载。
2. 空白 iOS 先 read，再 start 和 resume。read 由驱动取对端生成的两个 ZIP，注入文件选择器，在登录页断开测试传输，分别核验损坏副本和原包。另测的照片与短视频使用独立虚构样本。
3. 清除 Android 专用测试安装后 read，核对 iOS 输出。测试文件交接替代系统分享，不向外部服务发送。结束后正常停止服务、移除转发、清理专用测试安装及临时设备。仅验证同一 Mac 上的隔离模拟环境。

## v0.12.0 手动安排一天

在 server 目录用隔离测试配置（YY_ENV=test）运行 `python -m tests.exit_fixture`，只用其临时 schema、注册和资格核对接口。Android 只读实例用 adb reverse 转发 18765，iOS 使用默认设备集的临时模拟器。两端分别从干净安装开始，先 start 后 resume，保留同一安装，串行运行。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18765 --dart-define=MODE="$MODE" integration_test/daily_plan_test.dart
```

驱动注册虚构成人，点击首页「小家 · 运动」，核对资格后注入身份传输断网。填写散步 18:00 起 20 分钟，取消瑜伽修改，再改至明天。重启后从恢复登录页同名入口核对今天为空、明天原时段仍在。结束后关闭测试服务、转发和临时实例。账号隔离、重登与撤销另见 test/daily_plan_test.dart。

## v0.12.1 登记一次实际训练

沿用上节隔离回环服务与双端串行方式，目标换为 `integration_test/training_test.dart`。每端用独立的虚构账号和空白安装，MODE=start 从首页建今天的计划并记实练。保留安装后 MODE=resume 从离线恢复页核对计划、感受和累计，再更正为全部完成或跳过。传输断网由驱动注入。旧四字段升级、历史日期、换号和冲突用 `flutter test --no-pub test/daily_plan_test.dart` 验证。

## v0.12.2 回顾七天进展

沿用 v0.12.0 的隔离回环服务、双端串行命令和两次启动方式，目标换为 `integration_test/week_test.dart`。先从首页核对空状态并创建今天的计划，驱动向该虚构账号的安全存储补入三条历史计划，再从回顾逐日登记。重启从恢复页复查并更正。传输离线由驱动注入。运行 `flutter test --no-pub test/week_test.dart test/daily_plan_test.dart` 核对日期窗口、模拟午夜、换号、后台锁定和资格拒绝。

## v0.12.3 选择模型并填写 API Key

首页 → 我的助手 → 选择模型。默认 DeepSeek-V4.1-Flash，也可选自定义并填写硅基流动对话模型 ID。填写该服务商的 API Key，确认成年和外发范围后保存。测试可跳过，测试与发送可能由硅基流动计费。离线或核权失败可继续手动操作。

模拟器回归使用 integration_test/model_settings_test.dart，指定隔离回环 YY_API_ORIGIN。首次加 --no-uninstall 保留测试应用，再以相同地址加 --dart-define=RESTORE=true 重启，核对并删除虚构密钥。模型传输由测试替换。

## v0.12.4 更换或清除密钥

在「我的助手」顶部点模型名进入设置。改用本机模式后可从「选择模型」重新进入删除。删除只作用于本机，吊销请到服务商操作。保存新设置后清空当前对话和引用，避免沿用旧上下文。

integration_test/model_settings_test.dart 使用独立回环身份服务与注入的固定模型响应。先用默认参数构建，再保持同一安装和服务源以 RESTORE=true 构建重启。仅用隔离模拟器和虚构账号。切换服务商、并发清理及注销回执用 chat_service_test.dart 和 identity_repository_test.dart 验证。

## v0.12.5 发送前核对

在线「我的助手」输入问题后点加号，选择一项，阅读本次范围和正文再确认。直接发送不沿用上次附加内容。仅本机偏好不参与选择。

在隔离模拟器和临时身份服务运行 `flutter test integration_test/model_settings_test.dart -d 设备号 --dart-define=YY_API_ORIGIN=本地服务根地址`。仅用虚构账号和注入客户端。检查 REVIEW_OK（三个单条请求、取消不增加请求）及 CHANGE_OK（换号隔离）。来源权限、两连接换钥、超时等见 `flutter test test/chat_service_test.dart`。

### v0.12.6 家庭范围

沿用上节的本地身份服务和模拟传输，在隔离的全新测试安装上执行。驱动为首个虚构账号准备家庭，首页打开「我的助手」，同机按甲、乙、甲顺序使用自定义模型。核对 REVIEW_OK、SCOPE_OK、CHANGE_OK。共五次模拟请求，包含甲的三次普通或偏好提问、乙的秋风和甲的冬雪。敏感输入、带引用的敏感提问及指定家庭下无法归属的账本均不得增加调用。换号由驱动执行，选择家庭、设置虚构密钥、发送和引用走页面。测试用不同回环端口隔离安全存储。不得用真实密钥或启用实际传输。

专项测试 `flutter test --no-pub test/chat_service_test.dart` 另以可控等待检查发送前切换、撤权、家庭版本、回复来源和迟到结果。本人模式下按日程所属成员、有效共同账本和本人已接受待办分别核对。选定家庭后禁用无法按家核实的两种汇总。

### v0.12.7 AI 使用中心

使用隔离回环身份服务、全新模拟安装及注入的模型客户端。先运行 `flutter test --no-uninstall integration_test/model_settings_test.dart -d 设备号 --dart-define=YY_API_ORIGIN=回环服务地址`，再用同一服务加 `--dart-define=RESTORE=true` 核对重启。USAGE_OK 表示从首页进入本人的使用中心，五次模拟请求中仅四次归属当前账号。按月筛选、临时单价、重复回执、异常与清除见 `test/chat_service_test.dart`。

### v0.12.8 按月提醒并限制费用

沿用上一节的双次运行。BUDGET_OK 检查虚构单价下的提醒取消、调低限额后拒发，两者均无新增模型调用。RESTORE_OK 另查重启后的限额、拒发及删除测试密钥。仅在隔离环境运行，不接真实模型。更换模型后可先跳过测试保存，再从使用中心按新报价设置。试算区临时单价不改变预算。

### v0.12.9 停用外部 AI

在隔离模拟器中以同一回环地址、同一安装运行 integration_test/model_settings_test.dart。首次和 RESTORE=true 均带 --no-uninstall。先核对 DISABLE_OK，再核对 RESTORE_OK。随后断开身份服务，分别以 --dart-define=OFFLINE=save 和 --dart-define=OFFLINE=read 冷启动，核对离线改期、保存与跨进程读回。仅用虚构账号和模拟模型传输。test/chat_service_test.dart 覆盖并发停用、未知费用和模拟本机草稿，不加载模型。

### v0.12.10 可选的连接测试

在隔离模拟器和全新回环身份环境运行 `flutter test --no-pub -d 设备号 --dart-define=YY_API_ORIGIN=回环服务地址 --dart-define=PROBE=true integration_test/model_settings_test.dart`。PROBE_OK 表示跳过测试直接提问，随后用候选密钥模拟成功、401、402、超时，取消修改后用旧密钥再提问。合计六次注入请求。自动化回归见 test/chat_service_test.dart。

### v0.12.11 用模型整理成人清单

在隔离模拟器与独立回环身份服务运行 `flutter test --no-pub -d <设备> --dart-define=YY_API_ORIGIN=http://127.0.0.1:18173 --dart-define=SHOPPING=true integration_test/model_settings_test.dart`，Android 先转发同端口。用空白测试安装，驱动配置虚构模型并注入 MockClient，从待办进入物资补货。核对拒发、取消、两次请求全文、同名行映射、超时、本人建单、清钥后手填与同名提示。完成标志为 SHOPPING_OK。

### v0.12.12 AI 生成训练草稿

在隔离模拟器与独立回环身份服务运行 `flutter test --no-pub -d <设备> --dart-define=YY_API_ORIGIN=http://127.0.0.1:18174 --dart-define=TRAINING=true integration_test/model_settings_test.dart`。Android 先转发同端口。驱动配置虚构凭据并预置当天计划和实练，从首页进入运动。核对取消零请求、超时、违规动作、有效结果和完整请求体，逐次比对本机记录。选项与时间反例见 test/training_draft_test.dart。

## v0.12.13 审改并采用草稿

在隔离本机身份服务和全新虚构账户环境运行。Android 先反向转发 18175，iOS 用默认模拟器设备集。两端串行在 mobile 目录执行 `yangyang --here flutter test --no-pub --no-uninstall -d 设备标识 --dart-define=YY_API_ORIGIN=http://127.0.0.1:18175 --dart-define=ADOPT=true integration_test/model_settings_test.dart`。首轮预置骑行，走首页运动入口，替换末步并从 80 秒改到 20 秒，先取消与放弃，再重新生成并采用。驱动补入 17 分钟虚构实练。终止应用，保留安装，加 `--dart-define=RESTORE=true` 再跑一轮，检查计划和实练。另用 TRAINING=true 替代 ADOPT=true 可验证当天已有实练时阻止替换。模型为 MockClient，勿连接真实凭据。单元边界见 test/training_draft_test.dart。

## v0.12.14 在本机整理训练进展小结

使用全新虚构账号和隔离的回环身份服务，Android 先反向转发 18176。在 mobile 目录分别执行 `yangyang --here flutter test --no-pub --no-uninstall -d 设备标识 --dart-define=YY_API_ORIGIN=http://127.0.0.1:18176 integration_test/week_test.dart`。保留安装、终止应用，加 `--dart-define=MODE=restore` 重跑。首轮补入历史计划，界面登记三次。两轮回查各条计划与感受，核对 32 分钟、上周空态和零模型请求，恢复轮更正为 35 分钟。跨期、组合训练、换号与成人限制见 test/week_test.dart 和 test/daily_plan_test.dart。

## v0.12.15 票据识别草稿

在 mobile 目录用独立回环服务与空白虚构账号。Android 反向转发同端口。两端串行执行 `yangyang --here flutter test --no-pub --no-uninstall -d 设备标识 --dart-define=YY_API_ORIGIN=http://127.0.0.1:18177 integration_test/local_receipt_test.dart`。保留安装，进程退出后加 `--dart-define=READ_BACK=true` 复查并删除。驱动注入合成 PNG、空字节和取消结果，原生识别及存储走真实实现。单测见 test/local_receipt_test.dart。收货关联付款仍使用 integration_test/receipt_test.dart。

另测系统选图时在隔离模拟器相册预放商户为「月亮商店」、实付 39.07 元的合成票据，以 `--dart-define=SYSTEM_PICKER=true` 运行首轮命令，在系统选择器点选该图。测试结束移除合成图片。

## v0.12.16 AI 语音记小事

在 mobile 目录用新的回环测试服务及空白测试安装，Android 先反向转发同端口。依次执行 `yangyang --here flutter test --no-pub -d 设备标识 --dart-define=YY_API_ORIGIN=http://127.0.0.1:18178 --dart-define=VOICE=true integration_test/model_settings_test.dart`。先读原生 available，再替换语音通道，模拟权限拒绝、虚构转写和迟到回调。禁止在此流程采集环境声音。模型使用 MockClient，核对调用正文、重复待办、收音取消以及家庭与账号版本变化。测试设备报告支持不代表有可用语言包或完成真实转写。

## v0.13.0 自选备孕与孕期入口

使用全新隔离回环服务和虚构家庭。先为测试本人和伴侣建家，在服务副本用 `python -m tests.seed_registration_consent 虚构本人ID` 准备一次同意。驱动在进入产品前为长辈关系准备虚构孩子，已有该关系时直接复用。Android 反向转发同端口。两端分别在 mobile 内保留安装，按 start、pause、restore 顺序运行，每轮退出进程。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d 设备标识 --dart-define=YY_API_ORIGIN=http://127.0.0.1:18179 --dart-define=MODE=start integration_test/personal_tools_test.dart
```

第二轮阻断身份请求，冷启读回已选入口并暂停。第三轮仍离线，确认关闭后恢复回环请求，点「重新连接」再查。切家信号和提醒通道由驱动注入，不能替代系统通知或真机验证。

## v0.13.1 个人经期记录

沿用上版虚构家庭、建档同意、保留安装与三轮命令，回环端口改为 18180。start 从实际入口记录闰日、切换、换号并回到本人。pause 离线冷启后更正开始日、补记结束并暂停。restore 离线确认关闭，重新连接，启用后核对原记录并确认删除。不要在各轮之间卸载或清空存储。仅使用专用模拟器和隔离服务。

### v0.13.2 手动计时复测

沿用上节虚构家庭和三轮命令，本版隔离端口为 18181。首次配对后在临时服务为本人准备建档同意。start 记录经期，再分别开始两类计时，更正为跨年附近的开始时间，换号检查隔离。pause 保留安装离线冷启，核对两条未结束的原时间，补记胎动结束、手动结束宫缩、撤销胎动并检查宫缩，再更正经期并暂停。restore 再次离线冷启，重连确认仍关闭，重新选择并核对、撤销剩余记录。网络错误、切家信号和提醒通道由驱动注入。

### v0.13.3 陪同任务

在待办展开「家庭日程与指派」，打开共享日历并选定家庭，进入「陪同任务」。出发时间按本机 YYYY-MM-DD HH:mm 输入。请在预览核对接收人秧秧 ID、时区和地点。只有对方接受后才约好，双方均可单独取消。不要在地点写入医疗信息。离线不缓存任务，恢复后刷新核对。

### v0.13.4 待产包清单

在专用模拟器、隔离本地服务以两个虚构账号试用。在 mobile 中为每台设备选择不同的九位虚构手机号前缀，Android 反向转发回环端口。保留安装依次运行以下两轮。

```sh
for restart in false true; do
  yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18183 --dart-define=PAIR="$PAIR" --dart-define=RESTART="$restart" integration_test/hospital_bag_test.dart || break
done
```

第一轮用本机接口准备库存和已备数量，离线错误由传输层注入，重连后进入待办，添加未选物品、填写重叠数、按缺口建单并预览发出。第二轮保留安装，核对离线恢复、重连、重复建单和已购确认，再换到收件人接受。手动试用时从「待办 → 待产包清单」开始，在「家庭日程与指派」开启本次同步，回到该条采购待办选人。

### v0.13.5 给未来的宝宝写信

打开「小家 · 个人工具 → 私人书信」，或在孕期入口选「给未来的宝宝写信」。保存后按序号回看。关联仅用于本人标记，先核对家庭和孩子，再确认孩子已出生。离线仍可读原信。孕期回看提醒只在个人工具显示。

在独立模拟服务为每台模拟器分别使用未注册的 139 开头虚构手机号，预留同尾号的 138 测试账号。Android 需反向转发回环端口。保留安装，在 mobile 下分别以 MODE=start 和 MODE=restore 运行。两次之间仅在隔离服务副本执行 `python -m tests.seed_registration_consent "$AUTHOR_ID" --solo`，提供该虚构作者的模拟同意。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18184 --dart-define=PHONE="$PHONE" --dart-define=MODE="$MODE" integration_test/baby_letters_test.dart
```

### v0.13.6 暂停孕期安排

打开「小家 · 个人工具 → 暂停并关闭入口」。可点「只读查看原记录」。联网点「联网核对我发出的陪同」，按家庭和编号逐条保留、撤回邀请或取消陪同。对方从「待办 → 家庭日程与指派 → 共享日历 → 陪同任务」刷新核对。

隔离服务用 tests.test_child_registration.pair 创建两组虚构伴侣，Android 用 9186，iOS 用 9188。Android 将 18185 反向转发到本机同端口。每台保留安装，依次运行 MODE=start、restore，重测使用新的 PAIR 和下一号码。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18185 --dart-define=PAIR="$PAIR" --dart-define=MODE="$MODE" integration_test/pause_review_test.dart
```

### v0.13.7 只提取陪同时间

按[操作路径](../docs/PRD.md#v0137-只提取陪同时间)核对本人日历和陪同两端。仅在隔离测试库用 tests.test_child_registration.pair 准备虚构伴侣，每轮用新号码，Android 9304、iOS 9302。服务监听本机 18186，Android 反向转发同端口。同一设备在同一本地日期保留安装，依次运行 start、restore。前一轮保存明天检查时间并开启提醒，后一轮离线恢复，联网后核对预览、过时确认、接收与搜索。不要使用真实资料。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18186 --dart-define=PAIR="$PAIR" --dart-define=MODE="$MODE" integration_test/companion_time_test.dart
```

### v0.13.8 个人周期趋势

在隔离测试 schema 用 tests.test_child_registration.pair 准备虚构账号，PAIR 取 9400 到 9418 之间未用的偶数。服务只监听本机 18187，Android 反向转发同端口。每端保留安装按 start、restore、paused 顺序运行，后两轮启动时注入断网，再恢复传输。[个人日历操作](../docs/PRD.md#v0138-个人周期趋势)

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18187 --dart-define=PAIR="$PAIR" --dart-define=MODE="$MODE" integration_test/cycle_trends_test.dart
```

### v0.13.9 周期提醒与私密导出

沿用上版隔离服务和虚构伴侣，端口改为 18188。每端独立账号，周期选 9400 至 9418 的偶数，依次 start、restore、paused。陪同另选 9300 至 9318 的偶数，依次 start、restore。保留安装。测试从实际界面进入，分享替身读生成文件、模拟插件同名复制与失败、取消和成功。不会选真实接收者。断网和通知通道也由驱动模拟。参见[验收范围](../docs/review.md#v0139-周期提醒与私密导出)。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=YY_API_ORIGIN=http://127.0.0.1:18188 --dart-define=PAIR="$PAIR" --dart-define=MODE="$MODE" "integration_test/${SUITE}_test.dart"
```

SUITE 分别为 cycle_trends 和 companion_time。临时服务副本保留 mobile/integration_test/backup_sample.dart，单独测试数据库逐 schema 运行迁移和测试。

### v0.13.10 备孕资料夹

在独立临时 PostgreSQL 和本机模拟服务中，仅用虚构数据。服务端临时副本须包含 mobile/integration_test/backup_sample.dart。下例服务只监听本机 18742，Android 用 adb reverse 转发同端口。每套测试使用新号码，同一台模拟器依次运行 start、restore，保留安装。两端串行运行。

```sh
yangyang --here flutter test --no-pub --no-uninstall -d "$DEVICE" --dart-define=PAIR="$PAIR" --dart-define=MODE="$MODE" "integration_test/${SUITE}_test.dart"
```

- preparation 使用偶数 9400 至 9418，首次自动注册下一号码。本人从实际入口操作，选图通道注入虚构 PNG，核对冷启读回的全部字节及原图宽度。断网与通知通道由驱动模拟。
- companion_time 使用偶数 9300 至 9318，先在隔离服务用 tests.test_child_registration.pair 建虚构伴侣。通过资料仓库预置报告，检查陪同邀请字段、收件及家庭搜索。
- personal_tools_test.dart 覆盖选图失活及迟到回调、换号、写入回滚、注销清理和周期导出。不要用真实健康资料、相册或生产服务测试。

### v0.13.11 长期个人健康日历

沿用上版两套命令与不同虚构号码，保留安装，各端分别以 start、restore 运行。使用独立 PostgreSQL 临时容器与 schema，服务测试副本须含 mobile/integration_test/backup_sample.dart。

- preparation 先在未选阶段时打开长期个人健康日历，填写虚构感受、睡眠、问题并更正。离线冷启读回，暂停重连后核对并确认删除，再查原资料夹。
- companion_time 从本人仓库预置手记，切到另一个虚构家庭成员的真实首页，检查阶段词与正文，随后核对陪同邀请和家庭搜索。拦截请求并统计通知展示调用。
- flutter test --no-pub test/personal_tools_test.dart 覆盖月份定位、冲突、损坏、迟到写、注销、周期导出与提醒回归。只用模拟存储和虚构数据。

### v0.13.12 孕周手册

沿用 v0.13.10 的回环服务和串行命令。SUITE=week_guide，PAIR 取 9500 至 9518 中未用的偶数，start 注册下一号码，保留安装以 restore 冷启。图文正向测试要求设备日期在资料有效期内，过期先复核来源。另用 companion_time 和独立 9300 段虚构伴侣组，按上版方法建家，预置两对象笔记后核对邀请、接收和搜索。服务测试副本包含 mobile/integration_test/backup_sample.dart。禁止在原数据库做迁移测试。

### v0.13.13 检查报告整理

沿用 v0.13.10 的隔离服务与串行命令。SUITE=report，PAIR 取 9600 至 9618 中未用的偶数。每台模拟器用新号码，先 start 再保留安装以 restore 冷启。驱动绘制两条虚构完整项目及一条缺项，注入选图字节，receiptOCR 转发至原生通道。只允许记录此合成样例的识别结果。核对两项校正、移除首行、原有值防误删、取消、离线回看和暂停重连。另按 v0.13.10 运行 companion_time，预置本人核对值及原图。personal_tools_test.dart 覆盖无法识别、原图单存、范围失效、迟到回调、后台遮挡、回滚与私密导出。不要接入真实相册、健康资料或模型。

### v0.13.14 家庭准备清单

沿用 v0.13.10 隔离服务，Android 转发本机 18742。每端使用独立九位虚构号码前缀 PAIR。按 v0.13.4 的 hospital_bag 命令将服务地址改为本机 18742，保留安装依次运行 RESTART=false、true。先预置旧物品和库存，再走个人工具与待办，冷启后换收件人接受。另按 v0.13.10 的 companion_time 运行两轮，预置院单、分工、名字、自写信和报告，核对收件人首页、搜索、请求及通知通道。

### v0.13.15 孕产饮食与课程

「小家 · 个人工具 → 孕产饮食与课程」独立使用，不必选择孕期。新增收藏时填写标题和来源，餐食可展开「选择食材与用量」。展开已保存餐食，点「生成买菜单」，勾选并确认后到「待办」查看。个人禁忌不会自动筛选食材。音乐只记来源。

用隔离模拟服务运行 flutter test --no-uninstall integration_test/meal_favorites_test.dart。每个平台使用不同的虚构 PAIR 九位前缀。保留安装与服务数据，以相同前缀加 --dart-define=RESTART=true 再跑一次，先核对离线重启再换到接收账号。测试会创建关系和采购邀请，仅用于一次性环境。

### v0.13.16 产后恢复与陪护

小家 → 个人工具 → 产后恢复与陪护。按示例填写本地时间，可单记心情，或为休息、随访开启页内提醒。切换或暂停后需要手动重开提醒。代班另选任务和时间，加入本人待办后，在待办开启指派同步，展开该项 → 指派负责人 → 选择一人 → 核对并确认。删除该待办停止共享。

模拟回归使用 integration_test/postpartum_recovery_test.dart。每台模拟器用独立虚构 PAIR，首轮及第二轮都传 --no-uninstall，第二轮增加 --dart-define=RESTART=true。保留本机安装和同一隔离服务。

### v0.14.0 给宝宝留出生故事

「家人 → 给宝宝留出生故事」查现有档案，选豆豆，输入后保存，另点查看本人已关联的信件。无需开启孕期。只留本机，跨设备不合并。

本机隔离模拟服务使用独立测试库和单次虚构建档同意。对同一设备连续执行两次 `flutter test --no-uninstall -d <设备> integration_test/birth_story_test.dart --dart-define=PHONE=<虚构手机号> --dart-define=YY_API_ORIGIN=<本机回环服务>`，第二轮追加 `--dart-define=RESTORE=true` 核实会话摘要。可选 CHECK_EXPIRY=true 仅用于隔离夹具，第二轮在等待提示出现时结束该测试档案的代管授权。Android 需先反向转发测试端口。

## v0.14.1 按人选择首页

首页展开「按人选择首页」，按小家和档案选孩子，再选阅读或喂养。收起设置，核对每个入口下的对象。偏好只在本人本机生效，联网确认代管后展示，暂不能从入口新增记录。

在隔离的本地模拟服务运行 integration_test/child_home_test.dart。为每端指定不同虚构 PHONE 和回环 YY_API_ORIGIN，首次注册后分别给首次建家和第二个孩子注入单次测试同意。两轮均用 flutter test --no-uninstall，第二轮同设备加 --dart-define=RESTORE=true，校验安全存储中的会话摘要并直接查看首页。可选 CHECK_EXPIRY=true 在断网等待期间仅于临时库结束豆豆代管，重连应仅见弟弟。禁止使用真实账号或原库。

## v0.14.2 自定义常用记录

首页点「常用记录」，核对小家和孩子，输入洗澡后点「新建并记一次」。切换孩子试填不同名称，切回检查草稿归属。收起清空草稿。次日重选原档案，点「记一次 · 洗澡」，核对各条时间和其他类别。

沿用上节的隔离服务、两次单次同意、两端各自虚构号码和同设备两轮命令。两轮均加 `--dart-define=CUSTOM=true` 和 `--no-uninstall`。第二轮另加 `--dart-define=RESTORE=true`。只注入记录时钟，首轮 2026-12-31 23:59，次轮 2027-01-01 00:01。服务核权仍用数据库时间。可选 CHECK_EXPIRY 在第二轮等待期间结束测试代管。

## v0.14.3 调整常用入口

沿用上版隔离服务和 child_home_test.dart，两轮从第一轮起均加 --no-uninstall、--dart-define=COMMON=true 和 --dart-define=CUSTOM=true。首轮在未建家时打开两项个人入口，建档、记录并隐藏弟弟的喂养。第二轮在同一模拟器加 --dart-define=RESTORE=true，核对会话、重启后隐藏和恢复、原记录复用。仅需要测试重连撤权时再加 CHECK_EXPIRY=true，等待提示后在隔离库使豆豆的代管到期。

另用两名全新虚构账号单轮运行 COMMON=true、PHONE 和 PARTNER。两人经邀请确认建家，无孩子。点进两项个人功能，换到伴侣账号复核两个开关均关闭。不要复用冷启动测试的账号或在两轮之间执行换号。

## v0.14.4 记录一次喂养

沿用 v0.14.3 的 child_home_test.dart 两轮命令，第一轮起保留安装，使用全新虚构号码和隔离的 0074 服务。首轮分别从弟弟首页入口和豆豆的常用记录填入喂养，先试零值，再注入网络失败，重连确认。第二轮同设备和会话恢复入口，比较两条历史的发生时间、数量、单位、作者、实际喂养人、备注与记录时间。personal_tools_test.dart 用模拟存储和传输验证换账号、切档案、故障及撤权清屏。

## v0.14.5 记一次亲喂时长

沿用 v0.14.4 双轮参数及独立服务，首轮起保留安装，按虚构账号依次提供一次建家和第二次建档模拟同意。两名孩子分别保存瓶喂和仅时长的 15 分钟亲喂，注入离线提交 18 分钟，退出重进核对草稿。隐藏弟弟入口后冷启，核对原会话，恢复入口并复查历史。第二轮从服务响应确认只有原两条，手动提交后重进，核对表单清空、18 分钟仅一条和旧记录不变。

## v0.14.6 记录入睡

在隔离服务为虚构账号提供首次建家和第二个孩子的一次性建档同意。使用同一模拟器、账号和回环端口运行两轮，第二轮追加 --dart-define=RESTORE=true。Android 先反向转发端口。

```sh
yangyang --here flutter test --no-uninstall --no-pub -d "$DEVICE" --dart-define=YY_API_ORIGIN="$ORIGIN" --dart-define=PHONE="$PHONE" --dart-define=CUSTOM=true integration_test/child_home_test.dart
```

本例在传输层注入离线和回执丢失，确认原时间和会话摘要，服务端仍执行实际核权。

## v0.14.7 记录醒来

沿用上版双轮命令，服务迁移到 0076。首轮通过测试时钟将入睡置于前一天。第二轮恢复同一会话和草稿，重试入睡，在页面输入早于起点的时间并核对提示，再清空使用现在。注入断网和醒来回执丢失，两次重连核权并手动重试，检查历史和下一次入睡。模拟时钟仅用于集成测试。

## v0.14.8 记录排便

在隔离服务和专用模拟器执行 `flutter test --no-uninstall integration_test/child_home_test.dart -d "$DEVICE" --dart-define=BOWEL=true --dart-define=PHONE="$PHONE" --dart-define=YY_API_ORIGIN="$ORIGIN"`。使用全新虚构号码，按首次建家和第二个孩子分别注入一次模拟同意。同一设备原命令追加 `--dart-define=RESTORE=true` 冷启，核对会话摘要、本人及两位同名孩子的历史、草稿和手动重试。传输层模拟断网和丢回执。

## v0.14.9 确认一次已发生的用药

常用记录 → 本人或孩子 → 确认用药。填写实际时间和药名，核对相近记录后确认。历史可单独撤销误记。仅本机保存，联网核权。集成测试 child_home_test.dart 使用 MEDICATION=true、独立虚构 PHONE 和回环 YY_API_ORIGIN，分别准备一次单人建家及第二次建档同意。两轮均用 flutter test --no-uninstall，第二轮加 RESTORE=true，保持设备、服务地址和会话不变。

## v0.14.10 同步照护记录

从首页「常用记录」选择孩子。确认单次喂养或睡眠前核对范围。用药先存本机，点对应行的「同步这一条」后才共享给本家有效代管人。「核对本家同步记录」只读，前后半小时内的相近记录分别显示。断网期间未确认的用药输入只暂留本页。撤销待核对时请按原条重试。

集成用例为 integration_test/care_sync_test.dart。仅在独立临时 PostgreSQL schema 和虚构测试服务中运行，用 tests.test_parent_invitations.joint 创建编号 9651 的样例，受邀方 accept_joint，两名模拟监护人分别 approve。服务只绑定回环地址 19841，Android 使用 adb reverse。固定两台模拟器，依次以 PHASE 1 至 6 交替执行，奇数 Android、偶数 iOS。从首轮使用 flutter test --no-uninstall，设置 YY_SERVER_RECORDS=true 及 YY_API_ORIGIN=http://127.0.0.1:19841。后续轮次核对本机登录标识摘要。断网与遗失响应在请求层注入，服务端实际执行权限检查。

### v0.14.11 换班交接

使用独立的本地 0084 测试 schema。用 server/tests/test_care_grants.py 中的 bootstrap(client, engine, 9711) 创建虚构家庭，主要代管人用 managed-children 返回的本家目标在当天开始一次睡眠，饮食留空。两端使用同一个回环服务，Android 用 adb reverse 转发所选回环端口。按 PHASE 1、2、3、4 顺序串行运行，奇数为同一 Android，偶数为同一 iOS。首次也保留安装。测试会登录虚构账号，勿在日常设备运行。

```sh
flutter test --no-uninstall --no-pub -d "$DEVICE" integration_test/handoff_test.dart --dart-define=YY_SERVER_RECORDS=true --dart-define=YY_API_ORIGIN=http://127.0.0.1:18207 --dart-define=PHASE="$PHASE"
```

家人 → 照护权限。核对空饮食后撤回，再邀请睡眠代记。接班人接受、查看、确认接手、记录醒来。断网为传输层注入，联网核验草稿后不提交。发起人冷启预览后撤销，接班人冷启重查。不要将此演练记作真机、异机或正式身份验收。

### v0.14.12 筛选接班人可见内容

沿用 v0.14.11 的虚构家庭、启动参数和四轮顺序，改用空库 0085 单头及独立 schema，端口替换为本次回环端口。睡眠须在交班开始前且在开始当天。首轮起均使用 --no-uninstall。首次走家人 → 照护权限，冷启后走全部待办 → 准备交班。Android 交班人选发睡眠和核对醒来，iOS 姥姥查收后接手、记醒来。两端各自注入断网并重查。Android 核对旧条目消失，重新选发完成记录再撤销，iOS 冷启核对失效。每次重置服务须从第一轮重新开始。

### v0.14.13 AI 家庭交接

沿用上版的独立 schema、虚构家庭和 PHASE 1–4 命令，回环端口改为 18209。首轮起保留安装，每端再次运行核对本机会话摘要。两端查最近入睡原记录，切时段和断网后确认不再显示。姥姥记醒来后，交班人在重新选发时查准确时间和双方署名。

在我的助手用已启用的模型设置进入「润色成人通用交班模板」，正文不可追加。用 flutter test --no-pub test/chat_service_test.dart test/care_grants_test.dart 验证授权、拒绝、失败、普通聊天同文和清单失权。测试只用虚构配置及本地替身，勿输入真实密钥。

### v0.14.14 非家人临时照护

在独立模拟服务准备连续三个虚构测试账号。前两位用 server/tests/test_parent_invitations.py 的 setup 建家并创建豆豆，第三位用 register 单独注册。每端使用不同家庭。仅在专用模拟器运行，首轮会切换登录账号。下列命令中的设备、起始编号、完整 ID 和回环服务地址由本次测试提供。Android 先对该设备转发同一端口。

```sh
for phase in 1 2; do
  flutter test --no-uninstall --no-pub integration_test/temporary_test.dart -d "$DEVICE" \
    --dart-define=YY_API_ORIGIN="$ORIGIN" --dart-define=FIXTURE="$FIRST" \
    --dart-define=WORKER="$WORKER" --dart-define=PHASE="$phase" || break
done
```

第一轮从家人入口设置范围、领码并代记。第二轮复用安装和照护人会话，记录醒来，用发起人会话直接调用撤销接口，检查已打开页面与授权列表。

### v0.14.15 前台换班与通知

只在独立测试 schema 与两个专用模拟器运行。用 server/tests/test_temporary.py 的 arrange 准备四个连续编号的虚构账号。首号是发起人，首号加二是临时照护人。沿用用例的 INVITE、CLAIM 和 answer（默认含 take）完成真实本地授权。睡眠使用原请求，喂养另用一组编号并把 category 改为 food。调试服务只监听回环，Android 转发同一端口。

```sh
yangyang --here flutter test --no-pub --no-uninstall -r expanded integration_test/foreground_care_test.dart -d "$DEVICE" \
  --dart-define=YY_API_ORIGIN="$ORIGIN" --dart-define=FIXTURE="$FIRST" \
  --dart-define=OWNER="$OWNER" --dart-define=PHASE="$PHASE"
```

每次先等观察端完成构建并打开页面，再启动另一端。PHASE=1 先 Android（OWNER=true），见 observer ready 再 iOS（false）。PHASE=2 保持原账号和设备，先 iOS，见 waiting revoke 再 Android。PHASE=3 换第二组家庭，先 iOS，见 food ready 再 Android。若重做首轮或第三轮请另建虚构样本。授权已由服务夹具完成，登录由测试代码调用。页面进入、实记、合并和撤销由测试点击，断网用传输替身注入。

### v0.14.16 跨夜照护接力

在睡眠记录中按原入睡记录补记夜醒和再次入睡，核对重叠、不同结束时间和分日实际分钟。默认版双端验收见[实测记录](../docs/review.md#v01416-跨夜照护接力)。foreground_care_test.dart 的 OVERNIGHT 模式要求已准备同一虚构孩子、跨午夜入睡和第一段夜醒。使用独立本地服务，接班人与家长依次各跑 PHASE=1，再按相同顺序各跑 PHASE=2。两轮均使用 flutter test --no-uninstall，第二轮可传 EXPECTED_FIRST 和 EXPECTED_TOTAL 核对独立复算的分钟。

## v0.14.17 · 三代换班复跑

仅在空白的本地临时 PostgreSQL 实例和独立服务副本运行。副本保留 server 与 mobile/integration_test/backup_sample.dart 的相对位置，生成独立开发密钥，只在副本将 Settings.local 的端口改为 55217。核实数据库地址后升至 0087，在 127.0.0.1:18217 启动开发服务。禁止对日常库、试用库或真实服务运行。默认记录模式，使用专用模拟器。Android 先转发 tcp:18217 到同名本机端口，结束撤掉转发。

每端先在临时 server 目录用其虚拟环境载入开发变量，运行下列一次性夹具，再启动首轮。它只为启动后新建的虚构禾准备一次建档同意，不创建家庭、孩子或权限。

```python
import time
from sqlalchemy import create_engine, select
from tests.seed_registration_consent import Account, Membership, Person, Settings, seed

url = Settings.local().database
if (url.host, url.port) != ("127.0.0.1", 55217):
    raise RuntimeError("请核对临时实例")
engine = create_engine(url)
query = (select(Account.public_id).join(Person, Person.account_id == Account.account_id)
         .join(Membership, Membership.person_id == Person.person_id)
         .where(Person.nickname == "虚构禾", Membership.manages_roster))
def owners():
    with engine.connect() as db:
        return set(db.scalars(query))
before = owners()
for _ in range(600):
    fresh = owners() - before
    if fresh:
        actor, = fresh
        seed(engine, actor)
        break
    time.sleep(0.5)
else:
    raise TimeoutError("未发现新家庭")
```

在 mobile 目录将 DEVICE 指向同一台模拟器。首轮结束时该家庭 sleep_starts 应为零。第二轮在半小时内运行，不卸载、不清存储。两轮通过摘要比对会话。

```sh
for phase in 1 2; do
  yangyang --here flutter test --no-uninstall -d "$DEVICE" \
    --dart-define=YY_API_ORIGIN=http://127.0.0.1:18217 \
    --dart-define=PHASE="$phase" integration_test/generations_test.dart || break
done
```

仅在临时库核对。按创建顺序，每个完成演练的家庭应有已撤销、已自然到期、仍有效三个班次，写入数为 0、0、1。唯一实记署名云姨，作者与授权接收人一致。到期取数据库时钟判断。

```sql
SELECT g.family_id, g.status, g.ends_at <= now() AS elapsed,
       count(s.id), max(s.author), bool_and(s.author_id = g.recipient_id)
FROM care_grants g LEFT JOIN sleep_starts s ON s.target = g.grant_id::text
GROUP BY g.grant_id ORDER BY g.created_at;
```
