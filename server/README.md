# 秧秧本地身份服务

在仓库根目录执行。使用 Python 3.11、Docker Compose 和 PostgreSQL 17。手机号仅作为登录名，服务端用密码验证身份。开发和测试只用虚构数据。容器和 API 的端口均只绑定本机回环地址。

```sh
cd server
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
test -f .env || python dev_env.py
docker compose up -d --wait postgres
set -a
source .env
set +a
alembic upgrade head
python -m uvicorn yangyang.main:create_app --factory --host 127.0.0.1 --port 18742 --no-access-log
```

首次配置在本地生成随机数据库密码和身份密钥。`.env` 不入库，不要用其他机器的配置覆盖现有环境。换机后用独立的本地数据库与虚构账号。服务关闭时按 Ctrl+C，运行 `docker compose stop postgres` 可保留数据卷。

## 手机号和密码

- 新账号调用 `POST /v1/registrations`，提交 `phone`、`password`、`nickname` 和 `device`。登录调用 `POST /v1/sessions`，提交 `phone`、`password` 和 `device`（`ios` 或 `android`）。两者成功后返回设备令牌、昵称、秧秧 ID 和是否新建账号。重复注册返回 409，登录失败不会创建账号。
- 号码按中国大陆 11 位手机号格式校验。没有短信服务，不能证明持有该号码，也不能凭号码找回账号或认领家人档案。密码最多 128 个字符，去除首尾空白后至少 10 个字符，验证时保留输入原文。连续输错 5 次后暂停验证 5 分钟。
- 手机号和设备令牌存带密钥的摘要。密码采用随机盐和 scrypt，参数取 [OWASP 密码存储指南](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html#scrypt) 中的 N=32768、r=8、p=3。每台设备会话有效期 30 天。退出只撤销当前设备，换号要验证原密码并撤销其他设备。注销要先验证密码，再复核影响并单独确认。
- 迁移 `0038` 前备份数据库并停止旧进程。升级会撤销全部旧会话和未完成的儿童绑定申请，保留已有档案、关系与已设置的儿童密码。原先仅使用模拟短信的账号没有密码，禁止默认密码和自助认领。测试时请注册新账号。降级会丢失新密码，回退需恢复备份。
- 同步升级 App 和服务端。短信和模拟复核找回接口已下线，旧客户端需要升级。无需配置 `YY_SMS`。本服务仅在显式指定的开发或测试环境启动，明文 HTTP 限本机调试。

- 儿童绑定由登录后的监护人发起。调用 `POST /v1/bindings/accept` 必须传入本人手机号。旧无手机号账号须核对原密码并经监护人复核，旧会话不再可用。已移除 `/v1/bindings/login` 和 `/v1/bindings/phone`。

## 验证

在已激活上述环境的 `server` 目录执行。生成客户端时需先在 `mobile` 运行 `flutter pub get --enforce-lockfile`，并将 Dart 加入 PATH。

```sh
ruff check .
ruff format --check .
python -m pip check
alembic check
python -m pytest -q
python generate_client.py
git diff --exit-code -- openapi.json ../mobile/lib/api/client.g.dart
```

pytest 使用随机命名的临时 schema，检查迁移升级、模型差异、回滚及重新升级。测试退出时删除该临时 schema。FastAPI 输出 [OpenAPI](openapi.json)，生成器据此生成 Dart 请求和传输模型，认证状态由客户端数据仓库管理。变更接口时同时提交契约、生成结果和对应的测试。

## 伴侣邀请

登录后，`POST /v1/partner-candidates` 用完整秧秧 ID 核对对方的昵称和 ID。`POST /v1/partner-invitations` 提交相同 ID、新建意图 `new_family` 和请求 UUID。超时重试沿用相同 UUID。`GET /v1/partner-invitations` 只列出当前账号参与的邀请。待确认期间不会建立家庭。

受邀人通过 `POST /v1/partner-invitations/accept` 提交 `invitationId`，响应为双人小家。超时后仍使用原邀请号。通过 `GET /v1/families` 查看当前账号参与的小家，成员关系以当前查看者为准。已接受的邀请从待处理列表移除。此阶段只支持新建双人家庭。

### 处理邀请

- `POST /v1/partner-invitations/decline` 只接受受邀人的请求。`POST /v1/partner-invitations/withdraw` 只接受发起人的请求。两者均提交 `invitationId`。重复同一决定返回已提交的结果，冲突决定返回 409，并由客户端重新查询。
- `GET /v1/partner-invitations` 的 `items` 保留待确认列表，`history` 包含已接受、已拒绝、已撤回或已到期的记录。每项均提供 `expiresAt`。本地联调暂按发出后 7 天计算，旧邀请也从创建时间起算。
- `python -m pytest -q tests/test_invitations.py tests/test_invitation_decisions.py` 使用独立的 PostgreSQL 测试 schema 验证双向并发邀请、重试、越权、过期后反向重发和接受与撤回的竞争。

## 按孩子查看监护与代管

`GET /v1/child-roles` 只返回与当前账号直接相关且获准查看的名单。客户端不提交孩子编号、监护声明或名单。只展示小名、角色、本人标记和本人是否有资格参与监护确认。不得用手机号、档案号或家庭名单管理权推断资格。

先在同一个本地服务注册两个新的虚构账号。用各自的完整秧秧 ID 代替下方的两个参数，按顺序执行一次。

```sh
python -m tests.seed_child_roles 第一位测试账号ID 第二位测试账号ID
python -m pytest -q tests/test_child_roles.py
```

第一条命令仅用于开发或测试环境，向本地数据库添加两份无登录账号的虚构档案、建档署名和两组相反的测试资格。它会拒绝重复账号、未注册账号和已有监护或代管记录的账号。第二条命令只使用临时测试 schema。没有面向客户端的监护资格写入接口。

## 应用内确认

在专用的虚构数据环境中，启动本地服务前设置 `YY_TEST_CHILD_CONSENT=1`，要求 `YY_ENV=development` 或 `test`。开关默认关闭。应用在最后一步请求 `POST /v1/child-registrations/confirm` 或 `POST /v1/solo-children/confirm`，必须显式传 `guardianConsent: true`。只为当前账号本次操作创建并消费一次同意，失败全部回滚。不会返回同意凭据，也不授予监护资格。未接入正式监护核验，不使用真实儿童数据。

小名和亲子身份必填，出生日期选填，重试沿用原请求号和原内容。已有家庭须核对家庭、名单版本和管理权限，仅明确选择邀请时传伴侣秧秧 ID。运行 `python -m pytest tests/test_in_app_children.py -q` 检查权限、重复提交和可见范围。以下手工准备方式只用于旧客户端和独立接口测试。

## 模拟建档同意

在本机开发服务先用两个虚构账号确认建家。执行一次下方命令，只为指定建档人和家庭准备一条模拟同意。有效时间 30 分钟，用于本地调试。模拟账号管理多个家庭时还需传入 `--family-id` 和实际测试家庭编号。

```sh
python -m tests.seed_registration_consent 建档人的秧秧ID
```

`POST /v1/child-registration-checks` 核对管理范围、成员版本和已核验的模拟同意。`POST /v1/child-registrations` 提交时重新检查并消费该记录。相同请求号重试返回原结果。名单已更新时返回 `roster_changed`，客户端重新拉取并让建档人选择。模拟同意不会授予长期监护资格。无此记录时不创建档案，不开放客户端自行签发同意的接口。

## 亲子确认和共同代管

`POST /v1/child-registrations/with-parent` 在建档参数之外接收本家另一位成人的公开 ID（`recipientId`）。不邀请时仍用原建档接口。已有档案从 `GET /v1/families` 取该家范围内的 `childRef`、家庭编号和名单版本。使用 `POST /v1/parent-invitations` 分别邀请确认亲子关系（`parent`）或共同维护基础资料（`joint_basic`）。每次新操作用新请求号，传输重试保留原号。邀请在本地模拟环境有效 7 天。

`POST /v1/parent-invitations/decisions` 接收 `invitationId` 和 `decision`。发送人可撤回，接收人可拒绝，确认亲子关系时由受邀人选自己的称呼。代管邀请需要接收人接受以及每位有效监护人逐人确认。家庭外的有效监护人也需要分别答复。

在虚构家庭完成亲子确认后，可以用本地开发库中的已接受亲子邀请号模拟双方均通过核验。以下工具拒绝覆盖已有资格。它不写入同意或代管身份，客户端也没有签发资格的接口。

```sh
docker compose exec postgres psql -U yangyang -d yangyang -c "SELECT invitation_id, created_at FROM parent_invitations WHERE kind='parent' AND status='accepted';"
python -m tests.seed_parent_guardians 虚构亲子邀请号
python -m pytest tests/test_parent_invitations.py -q
```

## 逐人确认重大变更

- `GET /v1/guardian-reviews` 返回本人的待处理申请。当前支持共同维护孩子基础资料。发起人、受邀人和邀请中仍有资格的监护人可以核对自己的申请。单凭受邀身份不能看监护人名单。
- `recipientAgreed` 是受邀人接受的结果。`reviewers` 分列有效监护人本人、昵称与是否已同意。`canReview` 只允许本人在资格有效、名单未变化且未表态时答复。名单或资格版本变化时，`needsRecheck` 提示重新核对，旧意见不再展示。
- 沿用 `POST /v1/parent-invitations/decisions`。受邀人接受传 `accept_joint`。监护人单独传 `approve` 或 `oppose`。不接收代签人的身份字段。资格发生变化时，发起人可撤回待处理邀请后重发。若提交时发现资格不一致，服务端停止原申请并返回 `guardians_changed`，重发后每个人都要重新确认。
- 用 `python -m pytest tests/test_guardian_reviews.py tests/test_parent_invitations.py tests/test_solo.py -q` 复测唯一监护人、家庭外监护人、多人并发、资格变化及不同入口的可操作范围。仅适用本地模拟核验，不签发真实资格。

## 长辈邀请

- `POST /v1/elder-candidates` 核对名单管理权限、家庭、家庭内孩子引用、名单版本、祖辈称呼与目标账号。角色为 `maternal_grandmother`、`maternal_grandfather`、`paternal_grandfather` 或 `paternal_grandmother`。在相同参数上增加请求号后用 `POST /v1/elder-invitations` 发送。联调有效期为 7 天。
- `GET /v1/elder-invitations` 只返回本人参与的邀请。受邀人看不到其他家庭成员或其他孩子的信息。被拒绝、被撤回、过期或失效的邀请不再对受邀人显示家庭名与孩子小名。
- `POST /v1/elder-invitations/decisions` 接收邀请号与动作。仅收件人可以 `accept`、`decline`，仅发件人可以 `withdraw`。用 `python -m pytest tests/test_elder_invitations.py -q` 检查四人分别接收、两孩邀请同一人、并发撤回、过期、权限变化和越权请求。

## 长辈的家庭视图

`GET /v1/elder-families` 按当前登录人的受邀账号和本人档案核对已经成立的祖孙关系。返回的 `items` 只含家庭名称与本人已确认的 `ties`。每条关系包含孩子小名、称呼、邀请人昵称和原长辈邀请的六位尾号。参与另一个家庭的记录独立，家庭重名不合并。长辈确认一份邀请不会把另一个孩子的待处理邀请算为已加入。

运行 `python -m pytest tests/test_elder_families.py -q` 验证从三人两账号到七人六账号、家长与长辈的不同可见范围、多孩和同名家庭隔离。原有 `GET /v1/families` 继续仅供建家双方获取本家成员卡片。

## 家庭关系与个人备注

- 建家双方使用 `POST /v1/family-relations`，只传 `familyId`。返回当前家庭的名单版本、有效成员和已确认关系。祖孙与亲子关系从孩子指向对应成员，伴侣关系双向共用一条记录。长辈只能读取上节的受限视图。
- `POST /v1/member-labels` 接收 `familyId`、`rosterVersion`、`memberRef` 和 `label`。目标须是同一家庭的其他有效成员。备注最多 24 个字符，传空串清除。名单变化后先刷新再核对，不自动重试。
- 升级迁移至 `0010` 后，运行 `python -m pytest tests/test_family_relations.py -q` 核对待确认邀请、跨家与跨账号隔离、名单变化、账号停用及备注清除。

## 照护授权联调

迁移至 `0011` 后运行 `python -m pytest tests/test_care_grants.py -q`。全部数据为本地虚构样本。

- `GET /v1/care-options` 列出当前主要代管人可邀请的长辈。按家庭和孩子分组，需先在同一孩子下确认祖孙关系。
- `POST /v1/care-grants` 提交家庭、名单版本、孩子和长辈在本家的引用、`sleep` 或 `food`、`view` 或 `record`、带时区的开始与截止时间和请求号。`record` 表示查看和代记。本轮样本最长一天，同一发起人对同一孩子和长辈的同类待处理或生效授权时段不可重叠。
- `GET /v1/care-grants` 返回本人发出或收到且资格仍有效的照护邀请。仅受邀人可用 `POST /v1/care-grants/decisions` 接受或拒绝。
- `POST /v1/care-views` 按授权号和类别查询本次授权的样本。仅有代记权的接收人可额外提供请求号调用 `POST /v1/care-samples`。不得传入署名、孩子或其他家庭资料。正式喂养、睡眠和交班数据留到各自里程碑。

## 停止照护

迁移至 `0012` 后，发起人使用 `POST /v1/care-grants/revocations`，只传 `grantId`。待处理和已接受的授权均可撤销，重复撤销保留原时间。`revokedAt` 返回带时区的时间字符串，未撤销时为空串。到期状态按数据库时间判断，授权截止后不能再接受、读取或补记。

运行 `python -m pytest tests/test_stop_care.py -q`。使用隔离数据库内的两个设备会话检查撤销、到期、旧请求和重新授权，核对并发撤销与代记的先后顺序、其他类别隔离及原署名。未使用真实照护数据。

## 单独为孩子建家

新客户端按[应用内确认](#应用内确认)操作。旧接口迁移至 `0013` 后，在测试库用未管理小家的虚构账号运行 `python -m tests.seed_registration_consent "$ID" --solo`。该工具与指定家庭的 `--family-id` 模式互斥。模拟同意仅供当前账号使用，30 分钟内限一次。客户端无法签发。

- `GET /v1/solo-child-checks` 只核验本次同意。提交至 `POST /v1/solo-children` 的字段为同意号、请求号、孩子小名和本人的亲子身份。家庭由服务端创建。网络结果不明时用同一请求号和原内容重试。
- `POST /v1/solo-parent-candidates` 按小家、名单版本、孩子引用和收件人秧秧 ID 核对家长。发送和处理沿用 `/v1/parent-invitations` 和 `/v1/parent-invitations/decisions`。收件人通过 `GET /v1/solo-parent-inbox` 核对本人的邀请和已确认关系。
- 运行 `python -m pytest tests/test_solo.py -q` 检查并发建档、换人重试、同意过期、拒绝后重邀、复用成员、长辈与家长邀请冲突、共同代管另行审批和名单隔离。

## 核对已有孩子

升级至 `0014` 后，`POST /v1/child-profile-checks` 接收 `familyId`、`rosterVersion` 和 `children`。每项只传本家 `childRef`，限一份或两份不同档案。名单变化后按最新名单重新选择。响应按所选顺序返回小名、建档人、亲属关系的确认人和时间。不会提交建档、变更权限或合并内容。

如需验证同名同生日，准备一个只有两个同名无账号孩子的虚构家庭。用同一账号分两次建档，然后执行 `python -m tests.seed_twin_birthdays "$ID" --family-id "$FAMILY_ID"`。工具仅补入固定样本，不覆盖已有日期。核对页不接收或显示出生日期。两份档案的有效代管人相同且当前操作人为该代管人时，可以得到同日提示。未提示不能推断生日不同。

用 `python -m pytest tests/test_profile_checks.py -q` 复核并发、身份和范围限制、同名同生日、撤权与取消核对的结果。

## 一位家人关联多个孩子

1. 用 `GET /v1/families` 核对每份档案的 `linkedElders`。本人发出且未过期的长辈邀请号在相应孩子的 `pendingElderInvitations` 下。长辈端仍按本人身份查收和决定邀请。
2. 已在家的长辈继续用原秧秧 ID，通过长辈邀请接口逐个孩子核对。接受时沿用原成员，在指定孩子下新增一条关系。拒绝、取消或超时不改变原关系。
3. `GET /v1/care-options` 的 `childNumber` 按本家建档顺序显示。长辈关系、照护候选人和照护邀请的 `invitationTail` 用于人工核对。请求仍用原成员引用、邀请号或授权号，不能用序号或尾号指定孩子。
4. 运行 `python -m pytest tests/test_link_another_child.py -q` 检查重复接受、同名孩子、仅第二份可安排照护、分别授权和代记样本隔离。

## 共同代管授权与复核

迁移到 `0017` 后，`GET /v1/child-authorizations` 供孩子本人或有效监护人核对当前共同代管的范围和生效时间。每份授权有独立的随机引用，界面显示尾号方便核对。同名或同一时间生效的授权也分别保留。本人登录以已绑定档案的测试样本覆盖。孩子自行开通账号另按路线图实现。

`GET /v1/child-reviews` 列出本人可复核的最新共同代管变更及自己提交的处理记录。其他有资格的查看者只能看到争议已暂停。通过 `POST /v1/child-reviews` 提交原邀请号、争议原因和本次请求号。只处理尚未生效的变更。原邀请不能再生效，同一孩子与受邀人的共同代管须在结案后重新邀请和逐人确认。其他授权不变。

孩子本人或有效监护人通过 `POST /v1/child-reviews/withdrawals` 提交 `authorizationRef` 和 `requestId`。受理时立即将这一项从 `items` 移到 `suspended`，不改变亲属关系、独立监护资格或照护记录。复核期间不能绕过暂停重新邀请。相同请求可核对原回执，其他人看不到申请详情。

撤回案件可按下方流程补正和申诉，结案时将 `closed` 改为 `revoked`（撤回）或 `restored`（恢复）。撤回后如需再次授权，须重新邀请并逐人确认。恢复前核验双方账号、原确认记录、监护名单与版本、主要代管人和授权期限，恢复后更换授权引用。已有撤回案件时迁移拒绝降级，以保留历史和暂停状态。

仅在开发或测试环境使用本机模拟工具。复核号取自申请人响应的 `caseId`，每步前核对 `version` 和 `status`。不要在仓库保存响应。依次演练时在客户端完成中间两次操作。

1. 提交复核申请后，运行 `python -m tests.simulate_child_review "$CASE_ID" 1 needs_info`，在申请人设备刷新并选择「补正资料」，核对对象后模拟补交。
2. 进度变为 `supplemented` 后，运行 `python -m tests.simulate_child_review "$CASE_ID" 3 returned`，在申请人设备刷新，选择「发起申诉」并确认。
3. 进度变为 `appealed` 后，运行 `python -m tests.simulate_child_review "$CASE_ID" 5 closed`。核对结案记录和原有授权。客户端补正和申诉使用 `POST /v1/child-reviews/actions`，服务端复核当前资格、本人、步骤、版本与请求号。没有在线审核员接口，演练不接收真实材料。

运行 `python -m pytest -q tests/test_child_authorizations.py tests/test_child_reviews.py tests/test_child_withdrawals.py` 可复测身份隔离、授权有效期、案件可见范围、并发确认、补正申诉、重试和独立照护。

## 跨家沿用档案

迁移至 0018 后，用 pytest tests/test_home_joins.py 在隔离 schema 验证。GET /v1/home-joins 读取本人参与的邀请和代管候选，POST 同路径发送邀请，POST /v1/home-joins/decision 提交本人确认、代管选择、监护答复或取消。测试中的账号绑定和监护资格均为临时虚构样本。

### 本家成长代记

迁移至 0019 增加 growth_entries。使用 pytest -q tests/test_home_joins.py 核对两家分别记录、交接后两张旧凭据失效及无代管授权的伴侣被拒。仅在隔离测试库模拟交接生效。

### 扫码图像集成测试

仅限单台已启动的专用模拟器与虚构账号。另建临时 Python 环境安装 zxing-cpp 和 Pillow，在仓库根运行 `python tools/face_screenshot.py`。脚本按请求在内存解码模拟器当前整屏，仅向本机测试客户端返回伴侣码，测试后立即停止。Android 另用 adb reverse 转发 18742 和 18743 同号端口。启动本地身份服务，在 mobile 执行 `flutter test integration_test/face_test.dart -d 设备ID --dart-define=YY_N=5300`，每次换用两个相邻未用四位尾号。发起人操作界面，另一账号用 API 提交图像解码结果并接受。没有调用相机。

## 档案管理核验

本地复核工具仅限已登录用户申请独立管理档案，不能签发会话或重置密码。

### 独立管理

升级至 0023。在本地虚构家庭中给已绑定孩子设置模拟生日及监护资格。本人和监护人分别在账号页打开「独立管理档案」核对。成年后模拟复核员独立确认本人，再执行 `python mock_review.py 虚构秧秧ID independent`，五分钟内由本人输入一次。不得使用真实资料。复核申请仅登记，未接入人工处理服务。

迁移 0024 增加主要代管交接申请。GET /v1/bindings/primary 获取本人选项，POST 同路径提交 action 与当前 ref。按 tests/test_primary.py 和 tests/test_independent.py 中的 primary 分支复测，全部使用虚构身份和本地监护资格。

## 换绑验证

运行 `python -m pytest -q tests/test_profile.py` 验证冲突、错误密码、撤销其他设备和换号后的档案连续性。移动端 `profile_test.dart` 使用未用过的两位 `PREFIX`，先提交错误密码，再以正确密码确认新号码。

v0.8.0 仅用于隔离模拟环境。0039 添加生活文字副本，0040 添加撤销标记。两项须一并升级，禁止在保留请求或副本的情况下回退丢弃撤销标记。

0041 为原有设备会话补识别码，默认待核对。GET /v1/devices 查看本机和本人待批会话，POST /v1/devices 按码批准或明确恢复本机，均复验密码。仅在隔离测试 schema 执行迁移。回归见 tests/test_devices.py 和 tests/test_life.py。

0042 为现有会话生成独立范围编号，旧生活副本补序号，不创建接收许可。GET /v1/life 返回 scopes 和获准文字。POST /v1/life/scope 提交预览中一项并切换 enabled。名单或选择变化后重新获取，禁止自动重试旧确认。降级丢失接收设置且旧版无接收过滤，不可直接恢复旧服务对外读取。

### v0.10.13 独立目标复核（待真实异机）

仅使用获准的隔离测试环境和虚构资料。开发盘原库和 yy715 不升级。用新的临时 PostgreSQL schema 执行到 0049，并保持同一套隔离服务密钥。自动测试可在 server 运行 `yangyang --here .venv/bin/python -m pytest -q tests/test_backups.py`，测试自行建删 schema。独立进程、虚构签名和库存夹具只核查逻辑，不能作为实际异机证据。

1. 在授权范围内由验收人员按实物清点源机、目标存储和独立读回客户端。确认目标数据库在不同物理设备上，关闭源机后仍可独立重启和读取。不能用主机名、端口、同机模拟器、容器或另一目录证明异机。记录源会话、读回会话、目标盘归属和副本编号。未取得这些证据时保持服务变量 YY_ARCHIVE_WITNESSES 未设置。
2. 用独立可信测试客户端登录并由原设备核准。家庭须提前开通此设备范围，再分享测试记录。勾选个人记录或家庭，分别创建。离线保存个人恢复密钥。离页前记录各自的副本编号、条目和原件数量及 YY1 源清单核对码，独立交给验证人员。该码不可从副本或服务端反推补录。停止源应用和源机，重启目标服务。核对目标端未依赖源机或源缓存。
3. 在独立读回环境使用已核对的隔离服务回环入口 127.0.0.1:18742。运行 `yangyang --here .venv/bin/python verify_backup.py`，在支持隐藏输入的交互终端按提示输入已获准的独立测试会话、副本编号、源清单核对码和适用的个人恢复密钥。会话和密钥不放命令行。恢复密钥不发往服务。逐块验证摘要，私密块在客户端解密，核对归属、记录、原图及视频摘要并解码。缺件、错误密钥、撤权和损坏均不得出具成功回执。验证器自动从读回内容重算并比对源清单。没有核对码、摘要不符或错副本均中止。未配置证据密钥时仅报告核验结果。
4. 只有另获授权的独立验收环境才能为核实过的物理目标注册证据。读回客户端可从受控的 YY_WITNESS_KEY_FILE 读取独立 Ed25519 测试私钥的 32 字节原始文件。该密钥不交给服务，禁止在同机开发环境配置。使用 YY_WITNESS_RECEIPT_FILE 指向受控目录下尚不存在的回执路径。签名结果以 0600 权限独占创建，不写终端或日志。只有带 manifestVersion 1 的签名回执才可参与核验。由验收人员复核后放入服务只读目录 YY_ARCHIVE_WITNESSES 下的 `<副本编号>.receipt`。同目录 `<副本编号>.placement` 由独立管理者根据实物记录提供，JSON 字段 source 和 target 为不同物理设备的库存编号，sourceSession 和 reader 为已核验的源及接收会话编号，publicKey 为独立核验的读回公钥十六进制。配置、签名及凭据都不进 Git。应用无写入权限。物理身份依赖外部实物复核，不由软件推断。
5. 重新核对清单。只有合法签名、库存绑定、读回审计、时间、副本摘要、存储重读和家庭授权均通过才显示对应副本已备份。撤回库存登记、替换签名、损坏文件或取消授权应阻止成功显示。该时间只属于该份历史副本。删除、过期与旧备份合并仍须在恢复时重验。

### 0050 恢复清单联测

仅在虚构本地服务的独立 schema 运行。用 pytest tests/test_backups.py 检查 0049 → 0050、降级重建、无版本 YY1、错误摘要、过期会话、撤回、取消和双请求竞争。POST /v1/backups/restore 使用已登录可信设备凭据。每次绑定个人副本，keys 是排序去重的本人记录号摘要，禁止发送个人密钥、正文和附件。接口不提供查询其他会话核对码的能力。仅凭旧包或历史回执不能恢复。

双模拟器交接测试用默认 iPhone 17 Pro 先启动 mobile/integration_test/restore_pair_test.dart，看到 RESTORE_SOURCE_READY 后再在 Android 模拟器启动同一测试。两端使用相同的 --dart-define=RESTORE_PHONE=未注册虚构号码。Android 在测试时反向转发 18742 给本地 API、18743 给 iOS 测试进程。后者仅用回环地址传递临时核对码，代替人工抄录。测试密钥从虚构夹具生成，不适用真实数据。停用 API 转发后强停并重开 Android 测试应用，核对离线原件。结束时撤销转发、关闭模拟器和临时服务并删除本次独立 schema。

### v0.10.15 续传

沿用 0050。POST /v1/backups 的 status 沿用原请求的本人、编号、范围、块数和传输摘要，data 返回按块序号排列的 0/1 字符串，ready 表示已提交。未完成副本只允许原设备会话访问。重试前查实际存块。ready 时直接按块读回，校验失败不重写。仅在成功确认未完成且个人密文不可复用时，取消旧暂存再以新编号和新随机密文重建。网络、鉴权或查询错误均不能推断服务端副本消失。

在独立测试 schema 运行 `python -m pytest -q tests/test_backups.py`，覆盖并发首块、缺块、跨小时、重试计量和授权边界。未引入生产上传地址或真实计费。

### v0.10.16 封面与核验

视频 change 首次 preview 的二进制体只接受不超过 256 KiB、长边不超过 320 的 JPEG。摘要对应封面。原片请求和后续降权保持原协议。预览授权禁止读取原片。库存编号限 1–128 个 ASCII 字母、数字、下划线或连字符，不区分大小写比较。登记须由独立人员核实真实位置，别名不能代替实物证据。读回会话失信或到期后需重新核验。测试临时目录中的模拟登记不得用于运行服务。

### v0.10.17 家庭引用恢复

迁移 0051 增加 life_restore。降级移除恢复引用，不改分享和账目。POST /v1/backups/family 用 archive、family、digest 和空 confirm 取逐项结果，再提交原参数和返回的 ticket 作为 confirm。受信设备需已开启该家庭接收。接口不返回正文，失效凭据重新核对，缺失或损坏的块号从 1 开始。只在隔离测试环境运行 tests/test_backups.py。跨端测试先在源模拟器运行 family_restore_test.dart 并传 SEED=true，再在目标传 SEED=false，双方使用同一全新虚构 FAMILY_PHONE。仅限本地模拟服务。

### 0052 伴侣合影

本地测试服务的 /v1/photos/couple/list、change、read 独立于普通照片。仅受信设备按配对方向主动发送预览，禁止原图。撤回时保留失效编号，清除预览。回归用例见 tests/test_couple.py，使用 conftest 创建的随机测试 schema。

### 相册历史回归

在独立测试库运行 `python -m pytest -q tests/test_calendar.py::test_meal_invitation tests/test_profile.py tests/test_photos.py tests/test_couple.py`。测试夹具创建随机 schema，往返迁移后删除。普通媒体与伴侣预览复用家庭行锁，不需要新的迁移。

移动端在两个模拟器分别运行 photo_sync_test、video_sync_test、share_history_test 的 `--dart-define=ALBUM_HISTORY=true` 分支。仅对本地临时 API 使用，照片用例需在虚构家长首次检查建档资格前提供一次模拟同意（同 tests/test_child_registration.py 的 permit）。四位长辈通过实际邀请和接受接口加入，第二个页面视角使用已登记的虚构受信会话。双端互访另用 couple_test，Android 先启动并输出本次虚构 ID，iOS 以相同 PAIR_RUN 和对应 ANDROID_ID 启动。仅在具备可中断的回环代理时为 Android 设置 CUT。

### 0053 个人归档

升级新增 personal_archive，复合主键为本人档案与替代编号。降级删除本表，丢失已同步标记和版本，需从备份恢复设置。GET /v1/personal-archive 按当前会话返回本人有效及已解除配对，仅受信设备收到本人的标记。POST 同路径须本人受信会话，owner 与会话一致，并携带替代编号、归档状态和已知版本。版本冲突须重新核对。该接口不保存日期、原件、原始行号、共享许可或备份内容。验证见 tests/test_personal_archive.py，迁移往返在 pytest 临时 schema 中运行。

## 0054 人生档案库

三张影像授权表新增可空 shared_at，新授权按服务时间写入，旧授权保留空值。gift_copies 仅定义接收侧的标题、所属人、接收和移除时刻，未提供写入接口。仅测试夹具注入，后续送礼流程负责产生有效副本。降级将删除副本元数据与分享时间。GET /v1/timeline 仅供当前受信设备读取授权摘要。使用 conftest 的隔离 schema 回归 test_timeline、test_photos、test_life、test_couple 和 test_home_joins。

## 0055 档案文字预览

受信设备调用 GET /v1/archive/texts。成长礼文字副本的 byline 是署名，subjects 是封存时的作者和全部受保护对象标识，exporters 是本副本仍有效的导出批准人。仅由服务端维护，缺名单、未接收、已删除、少一人或没有署名均不返回。body 为空白时返回 missing，不把正文传到预览。旧记录不推断授权。接收和授权变更仍用独立测试夹具，未开放写入接口。

## 0074 喂养记录

仅在隔离的本地模拟库测试。升级新增 feedings，降级会删除实记，仅在可丢弃的空测试库做往返。用 pytest 运行 tests/test_feeding.py 与 tests/test_home_joins.py::test_two_households_independent_care，覆盖账号署名、过期与撤回、跨家同请求并发、只读与合并来源隔离。照护样例不会成为喂养实记。

## v0.14.5 亲喂时长

在 0074 上沿用 feed-record 和 feed-history，unit 为「分钟」时 amount 接受 1 至 1440 的整数值，feeder 和 note 可为空串。署名由登录会话决定。用独立测试库运行 `python -m pytest -q tests/test_feeding.py tests/test_home_joins.py`，覆盖两种单位的并发、权限和跨家请求号冲突。服务副本须保留同级 mobile/integration_test/backup_sample.dart，完整回归会读取该文件。

## v0.14.6 记录入睡

独立测试库升级到 0075。POST /v1/sleep-current 取当前可见起点，POST /v1/sleep-start 提交 target、occurred 和 requestId。署名由会话给出。运行 python -m pytest -q tests/test_sleep.py tests/test_home_joins.py tests/test_feeding.py，临时服务副本需保留同级 mobile/integration_test/backup_sample.dart。

## v0.14.7 记录醒来

迁移 0076 保留 0075 的进行中记录。有结束历史时主动拒绝降级。POST /v1/sleep-end 在入睡参数以外要求 sleepId，occurred 为带时区的醒来时刻。三个睡眠接口统一返回 items、history 和 conflict。历史保留原始起点与两次署名。独立测试库运行 pytest -q tests/test_sleep.py tests/test_home_joins.py tests/test_feeding.py。

## v0.14.8 记录排便

隔离库升级到 0077。POST /v1/bowel-history 和 /v1/bowel-record 均须登录。目标只接受 self 或有效代管组合引用。写入传 occurred、requestId、note，空备注传空串。服务取登录昵称，拒绝未来时间与替签。用 tests/test_bowel.py 验证锁等待、失权、防重和降级保护，用 tests/test_home_joins.py 核对同一档案跨家不可互读。
