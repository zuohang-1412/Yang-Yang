# 秧秧 · 换机接续

在新电脑上安装并登录 Codex，打开包含 `AGENTS.md` 和 `.git` 的项目根目录。如果电脑不能读取开发盘，可用 Git 从 [GitHub 的 dev 分支](https://github.com/zuohang-1412/Yang-Yang/tree/dev) 取得已推送的工作。

```sh
git clone --branch dev https://github.com/zuohang-1412/Yang-Yang.git
cd Yang-Yang
```

在已打开的项目中发一句话即可接续。

> 继续秧秧。先读 AGENTS.md 和 docs/HANDOFF.md，核对本地和远端进度，按现有授权继续。需要我决定时，一次只问一个问题。

## 插盘后打开哪个目录

| 电脑 | 工作区 | 已安装 Codex CLI 时的入口 |
| --- | --- | --- |
| Mac | `YangYang` 开发区的 `Projects/Yang-Yang` | 双击开发区的「继续秧秧.command」 |
| Windows | `YYSHARE` 交接区的 `Projects/Yang-Yang` | 双击交接区的 `Start-Windows.cmd` |
| 支持 exFAT 的 Linux | `YYSHARE` 交接区的 `Projects/Yang-Yang` | 在交接区根目录运行 `sh Start-Linux.sh` |

同一时间只编辑一份工作区。离开 Mac 前和回到 Mac 后，在 Mac 开发区运行「同步交接.command」。它只在两区均为干净的 `dev` 分支时将落后的一侧快进到较新的提交。两边有分叉时保留原状。它不推送至 GitHub。功能分支按 [PR 流程](delivery.md)另行同步。

遇到无法识别的分区，请取消初始化或格式化提示。交接区的 `Backup/Yang-Yang-dev.bundle` 是配置时的离线快照，恢复到新目录后再核对远端。两区都在同一块盘上，重要进展还要按授权同步到远端或独立设备。

## 当前交接 · 2026-12-20

| 事项 | 状态 |
| --- | --- |
| 授权 | 负责人于 2026-12-19 明确授权按既定路线连续开发。以 `dev` 为基线，按批内依赖逐项测试、审查、PR 合并和标记版本。覆盖常规后续开发，重大方案、产品规则、真实付费、生产发布和隐私风险仍单独确认。 |
| 已确认 | 18 项产品决定、六个入口交互、29 项特色功能。工程选型和先后顺序见 [M00](M00.md)。按里程碑推进，逐版本交付。应用验收 7 / 374，案例实测 1 / 58。 |
| 主开发机 | Apple Silicon Mac 已验证 Flutter、Android 模拟器、iOS 双 SDK 编译链接及本地 Python、PostgreSQL 工具链。iOS 26.2 模拟 iPhone 17 与 Android 16 API 36 模拟器同时在线，Flutter 均识别，`flutter doctor -v` 六项通过，测后已关闭。[v0.0.1 构建与验证](../mobile/README.md)记录了 iOS 运行时临时匹配、应用层断网和 Android 飞行模式。真机和发布签名未验证。 |
| 竞品复审 | [复审稿](../research/competitor-review.md)已核对 121 条线索和 3,070 条描述。[离线页](competitor-review.html)可查原文和依据。R01 已明确选择 A，合并同一项的已购状态，保留双方操作记录。其余按负责人授权沿用推荐。[19 组纳入验收，3 组保留后评](PRD.md#竞品复审补充)。无需逐项重问。新的分歧一次只讨论一个问题。 |
| 后续 | [M00 核对记录](M00-review.md)已更新。四种首次使用路径和两条失败路径完成网页走查，个人跳过邀请和喂养对象选择缺少完整演示。尚缺三位试用者独立反馈。S01 至 S06 仍有开放前验证项。M01 已完成至 v0.1.3。用[本地服务](../server/README.md)验证邀请、建家、撤回、拒绝、过期与并发结果，见 [B01 实测](review.md#b01-实测)。7 天有效期仅作本地联调参数。Android 模拟器曾有一次输入超时，错开本地构建与界面操作后冷启动复测未重现，保留后续观察。M02 已完成 v0.4.0。用[虚构角色样本](../server/README.md)验证两个孩子的不同监护与代管名单。v0.1.4 已核对一次模拟同意、名单版本、三人两个账号及另一位家长的可见范围。下一项 v0.1.5 将另一位家长的亲子确认与共同代管分别核验。A01 的旧日记隔离仍待记录功能验证。开发期仅模拟短信。 |

## 换机检查

- 先确认分支、最近提交和未提交改动。已检出的仓库不要重复克隆。联网时核对 `origin`，运行 `git fetch origin` 和 `git status -sb`。确认分支正确且工作区干净、仅落后时，可运行 `git pull --ff-only`。如有分叉，保留两边提交，先核实差异。
- 编辑文档只需项目文件。运行现有预览检查需要 Git 和 Node.js，主机已用 Node.js 22 验证。运行 `npm test` 可检查文档与预览，`npm run dev` 可启动本地预览。
- 仅在兼容的 Mac 上使用盘内的 Apple Silicon 工具。其他系统使用对应平台的 SDK。iOS 构建和模拟器验证在配好 Xcode 的 Mac 上完成。不要把原机的用户目录、工具缓存或密钥当作跨电脑依赖。
- 换机前记录未完成的任务和所在分支。仅 Git 已推送的提交可通过 GitHub 恢复。未提交文件、暂存区和本机后台任务不会自动随远端同步。退出模拟器和使用该盘的应用后安全推出。
