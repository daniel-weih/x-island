# x-island

[English](README.md) | **简体中文**

x-island 是一个 macOS 顶部悬浮状态岛，用来查看 Codex、Antigravity 和 Kimi Code 的额度、词元用量和会话状态。默认保持收起，鼠标移入后展开，可查看最近会话的模型、推理强度和上下文占用。

Codex 的账户、用量和会话索引来自本机 `codex app-server` 的只读接口。会话配置来自该会话本地 rollout 中最近一次 `thread_settings_applied`。Profile 昵称和头像通过 Codex App 当前使用的 Profile 接口按需读取，认证 token 只在请求期间保留于内存，不会写盘或输出到日志。x-island 不会解析会话消息正文，也不会调用消耗 reset credit 的接口。

## 模型数据自动更新

在「x-island 设置 → 模型评分与价格」中，点击刷新模型按钮，切换 **Codex、Antigravity 或 Kimi Code**。每个平台都可以跟随本机 CLI 当前默认模型，或从该平台的列表里指定一个模型。初次使用跟随 Codex，已有的模型选择和刷新周期会保留。切换标签可浏览模型，点击具体条目后保存到 x-island。

**手动和定时刷新都会消耗所选平台的额度。** 刷新模型负责识别标准 API 价格和 Artificial Analysis（AA）评分档位。比较表显示 Codex 目录中的模型和内置 Gemini 模型，隐藏 `persistent` 和 `ultra` 列，缓存保留对应记录。

`~/Library/Application Support/x-island/CodexConfiguration.json` 保存刷新平台、模型选择、目录、官方费率、AA 评分和更新周期。内置费率用于首次运行和升级补缺。刷新失败时保留上次有效数据，应用不会切换到其他平台重试。

点击「每 7 天」可选择常用周期，也可以输入 1～365 天。确认下次刷新时间后点击「保存」。如果缩短周期后已经到期，保存会立即触发一次刷新。应用在启动、唤醒和运行期间每分钟检查是否到期。到期尝试后按原周期继续计时，重启沿用同一计划。提前点击「立即刷新」时，成功后重新计时，失败则保留原计划。

## 界面预览

### 收起态

| 空闲 | Token 消耗中 |
| :---: | :---: |
| ![x-island 收起态](docs/images/ui/compact.png) | ![x-island Token 消耗动效状态](docs/images/ui/compact-consuming.png) |

### 展开态

![x-island 展开态总览](docs/images/ui/dashboard.png)

> 截图由内置离屏预览生成，额度、用量、套餐、日期和会话内容均为演示数据。

### 模型评分与价格

![AA 评分与每百万词元的 API 美元价格](docs/images/ui/model-info.png)

应用内的 AA 评分和 API 价格默认每 **7 天**自动刷新一次。

### 设置

![x-island 设置面板](docs/images/ui/settings.png)

## 词元用量

顶部「今日」合计已启用的 Codex、Antigravity 与 Kimi Code 词元用量。Codex 取当日账户汇总与本机记录中的较大值。展开「用量」可查看最近 30 天或 48 小时的堆叠柱图，柱体按已启用的 CLI 顺序区分样式：单 CLI 为实心，双 CLI 为实心与空心，三 CLI 依次为实心（Codex）、斜纹（Antigravity）与空心（Kimi Code）。悬停柱子可查看该时段各 CLI 的用量，悬停会话累计词元可查看对应明细。 [统计口径与费率来源](docs/token-estimate.md)

## 安装与运行

建议优先拉取最新代码并在本机自行构建；也可以直接下载最新版本安装。

> [!IMPORTANT]
> 当前项目未使用 Apple Developer ID 证书签名，也未经过 Apple 公证。直接下载 DMG 时，macOS Gatekeeper 通常会提示无法验证开发者或存在安全风险。若希望避免这类下载来源校验提示，建议采用下面的本地构建方式。

### 推荐：拉取源码并本地构建

要求：macOS 13 或更高版本、Swift 6 工具链、本机已安装并登录 Codex CLI。

首次获取代码：

```bash
git clone https://github.com/daniel-weih/x-island.git
cd x-island
```

如果已经克隆过仓库，请先更新到最新代码：

```bash
git pull --ff-only
```

直接运行：

```bash
swift run x-island
```

打包成 `.app`：

```bash
./scripts/package_app.sh
open "dist/x-island.app"
```

打包成带 App、DMG 文件与挂载卷图标的安装包：

```bash
./scripts/package_dmg.sh
open "dist/x-island.dmg"
```

DMG 构建并校验成功后，`dist` 只保留 DMG 文件，清除本次临时构建产物、暂存应用、预览及其他非 DMG 输出；本次打包的临时工作目录在成功或失败后都会清理。两个打包脚本都支持向 `swift build` 透传参数，如 `--sdk /path/to/MacOSX.sdk`。

新构建的 DMG 中，双击 **Install x-island（安装或更新）** 即可安装到“应用程序”。安装器会校验新版本、正常退出旧版、原子替换并重新打开，保留账户和偏好设置；校验或替换失败时保留或恢复旧版。这个入口也可避开 Finder 拖拽覆盖时偶发的重名错误。“应用程序”快捷方式仍可用于手动安装。

安装器完成并打开应用后会自动退出、弹出本次安装的 DMG，不显示 Dock 图标。再次打开同一个安装器时，如果已安装应用的内容完全一致，只会打开该应用，不会重复安装或重启它。安装或打开应用失败时保留镜像；镜像仍被其他程序占用时也不会强制弹出。

推送与应用版本一致的 `vYYYY.MM.DD` 附注标签（同日后续构建使用 `vYYYY.MM.DD-N`）后，GitHub 会在 Apple Silicon 构建机上运行安装器检查并生成 DMG。标签说明用作 Release 更新说明，上传后的 SHA-256 与构建产物一致才会正式发布。
如需重新触发发布，可推送 `release/<tag>` 分支；流水线仍从既有标签构建，不会覆盖已发布的附件。

### 直接下载 DMG（备选）

**[下载 DMG](https://github.com/daniel-weih/x-island/releases/latest)**

最新发布的 DMG 支持 macOS 13 及以上的 Apple Silicon Mac。安装包使用 ad-hoc 签名；首次启动若被 macOS 拦截，请在 Finder 中按住 Control 点按应用，选择“打开”。

### 开机启动

可在灵动岛设置中开启“开机启动”。默认关闭；开启后，应用只会在当前用户的 `~/Library/LaunchAgents/` 中写入 x-island 专用启动项，并从下一次 macOS 用户登录开始自动运行。启动项直接运行 x-island，避免 macOS 将后台项目显示为通用的 `open` 命令；旧版启动项会在新版启动时自动迁移并保持开启。该方式不要求 Apple Developer 证书或管理员权限；关闭开关只会删除 x-island 自己的启动项，不会影响其他登录项。

### AGY 执行状态

首次使用时，将 x-island 安装到「应用程序」，然后运行以下命令注册附带的 Antigravity CLI 插件。升级时，x-island 会将已安装的插件迁移到 `x-island-activity`，更新钩子的应用路径并保留自定义命令。

```bash
agy plugin install "/Applications/x-island.app/Contents/Resources/AgyActivityPlugin"
```

新开的 AGY 会话会加载插件。Codex 或 AGY 有会话在执行时，圆点会做呼吸动画。插件只在本机保存临时的执行记录。

Codex、AGY 和 Kimi Code 会话在面板底部混排，执行中的会话优先，其余按最近更新时间排列，超过可见行数时可滚动查看。

### 开发与验证

如果 `codex` 不在常见路径中，可显式指定：

```bash
CODEX_CLI_PATH=/path/to/codex swift run
```

运行离线检查，覆盖资源、安装器、解析与额度计算、截图、配置更新与迁移、运行时行为和打包：

```bash
./scripts/test.sh
```

配置测试默认使用离线样例。以下命令会实际读取官方费率、Codex 目录和 AA 评分，**消耗所选平台的额度**。测试使用临时配置文件，抓取、推理或校验失败时返回非零退出码。

```bash
./scripts/test-configuration.sh --live
```

可追加 `--refresh-provider codex`、`--refresh-provider antigravity` 或 `--refresh-provider kimi` 跟随对应 CLI 的默认模型。再追加 `--refresh-model <模型 ID 或别名>` 可为本次测试指定模型。

真实 DMG 弹出和桌面应用启动检查在桌面会话中单独运行：

```bash
./scripts/test-installer.sh --integration
```

日常检查不会启动桌面测试应用。集成检查使用的应用保留在 Git 忽略的 `.build/installer-launch-fixtures` 目录中，避免 Finder 仍在读取时路径就被删除。

打包时还会通过应用的 `--check-resources` 检查实际加载和解码图片、提示音，不启动业务服务或播放声音。运行时从已安装应用自身定位资源：背景图不可用时省略显示，任务提示音不可用时回退到系统提示音。

只读检查本机 App Server 连接（不会打印 token、邮箱和会话正文）：

```bash
swift run x-island --probe
```

渲染收起/展开、悬浮卡片、窄宽、无刘海、1x/2x 与数据边界状态的离屏预览矩阵：

```bash
swift run x-island --render-preview dist/previews
```

## 当前能力

- 顶部居中、全 Space 可见的无边框悬浮面板，并适配刘海屏与普通外接屏
- 鼠标进入实体刘海区域自动展开，离开刘海和展开面板后自动收起
- 收起态左侧显示本机消息触发的全部模型调用当日 Token 新增量；检测到 Token 持续消耗时，粒子从刘海侧向当日用量方向流动；有会话执行时亮绿点，否则显示灰点
- 显示 Codex、Antigravity 和 Kimi Code 的剩余额度和重置时间。在设置的「订阅额度显示」下拉框中可启用已安装的 CLI，并分别选择展开态和收起态是否显示。收起态最多显示三项。
- Kimi Code 显示套餐、月度共享和 5 小时剩余额度。悬停「月度共享」可查看编程和其他功能各自消耗了月度总额度的百分之几。收起时圆环优先显示月度余额，右上角红点表示 5 小时额度已用尽。CLI 仍返回周额度时会一并显示，缺少月度额度时圆环依次选用每周或 5 小时余额。
- `rateLimitResetCredits.availableCount` 显示可用 reset 次数；悬停可查看全部可用次数的到期时间
- Profile 头像、昵称、Codex 账户累计词元，以及合并展示已启用 CLI（Codex、Antigravity 与 Kimi Code）用量的柱图，可查看近 30 日或 48 小时
- 点击展开态的非会话区域可激活 Codex App，右上角依次提供截图复制、模型评分与价格、x-island 设置和退出按钮
- 灵动岛设置支持状态动效、Token 消耗动效、任务完成音效、品牌配色、界面语言、显示器选择与开机启动；任务完成音效与开机启动默认关闭；显示位置默认自动，也可固定到内建屏或任一已连接外接屏，目标屏断开时临时回退并在重连后自动恢复
- 配色旁的背景图开关默认开启并独立保存，关闭后可保留主题颜色而不显示背景图，切换主题也会沿用该偏好。
- Codex 账户套餐，以及最近会话的精简模型名（如 `5.6-Sol`）、推理强度和速度档位。执行中的任务优先展示，会话列表用 GPT、Gemini 和 Kimi 图标标识来源。
- 最近三条会话的近实时执行状态：执行中、空闲、已中断或失败
- 悬停会话累计词元可查看输入、缓存命中和输出。Codex 还显示推理词元，Antigravity 显示有用量记录的调用次数，Kimi Code 显示主 Agent 的缓存写入。
- 点击会话整行可通过官方 `codex://threads/<thread-id>` 深链在 Codex App 中打开
- 会话列表与执行状态每秒刷新，额度和账户统计每 5 分钟刷新；无菜单栏图标或手动展示入口
- 距上次刷新满 1 分钟时，展开灵动岛也会刷新额度

> 执行状态来自 CLI 与 App 共同写入的本地 rollout 生命周期事件，通常会在 1 秒内更新。若 Codex 进程异常退出、没有写入结束事件，长时间无活动的未闭合任务会降级为“状态未知”，避免一直误报为“执行中”。

## 数据边界

应用通过 stdio 启动一个本地 `codex app-server` 子进程，完成 `initialize` 后定期调用：

- `account/read`
- `account/rateLimits/read`
- `account/usage/read`
- `thread/list`

应用通过本机 Codex App Server 的 `model/list` 获取比较目录，通过 `config/read` 读取 Codex 默认模型。刷新模型列表分别来自 `model/list`、`agy models` 和 `kimi provider list --json`。Kimi 的列表输出仅在内存中提取模型别名和显示名。选择 Antigravity 或 Kimi Code 后，即使 Codex 目录暂不可用，仍可刷新缓存目录及内置 Gemini 模型。

应用从 `developers.openai.com`、`aistudio.google.com` 和 `artificialanalysis.ai` 读取公开资料，将对应的价格片段、模型标识和评分候选行交给所选 CLI。每次提取都在独立临时目录运行，Codex 使用 `codex exec --ephemeral`，Antigravity 和 Kimi Code 使用非交互模式，后两者可能在本机留下会话记录。指定模型仅对本次调用生效。应用校验模型返回的字段和档位，从官网原文读取数值。验证失败的条目保留原值，不同 AA 榜单版本的分数分开处理。

所有业务调用均为只读。为取得 App Profile 昵称和头像，程序通过本地 App Server 的 `getAuthStatus` 临时取得当前 token，然后请求 Codex App 当前使用的 `/wham/profiles/me`；网络会话使用无 Cookie、无磁盘缓存的临时配置，401 时最多刷新 token 并重试一次。该 Profile 路径不是公开契约，失败时自动回退为“Codex 用户”和昵称首字母占位，不会读取本机账户名或系统头像，也不影响额度、用量和会话状态。

程序还会在 `$CODEX_HOME/sessions` 与 `$CODEX_HOME/archived_sessions` 中只读发现本机 CLI、App、已保存的 `codex exec` 会话、Fork 与子代理，并扫描对应 `.jsonl`。它提取模型设置、带时间戳的 `token_count` 累计用量及 `task_started`、`task_complete`、`turn_aborted`、`error` 生命周期事件。当日和近 48 小时分时用量按每次模型调用后累计值的正向增量计算，重复通知不会重复计数。词元图表使用实际数量。Fork 从自己的 `session_meta` 创建时间开始计入，子代理则从首个 `inter_agent_communication_metadata` 活动边界开始计入，因此不会重复统计时间戳被重写的父会话历史。

Codex 日图按本地日期显示。今天和昨天分别取账户汇总与本机用量中的较大值，前天及更早只用账户汇总。48 小时图使用本机记录，包含当前小时。本机解析缓存已读取的用量，文件追加时只读新增内容，跨小时或日期时清除过期数据。最近会话列表、执行状态、累计词元和分时用量每秒刷新，本地全量会话索引每 15 秒刷新，额度每 5 分钟轮询，账户统计使用 5 分钟缓存，Profile 身份使用 15 分钟缓存。退出应用时子进程会一并结束。

Antigravity 的账户信息和额度通过本机 `agy` CLI 获取。程序优先读取状态行中的数据，必要时用 `agy usage --json` 查询额度。词元用量来自 `~/.gemini/antigravity-cli/brain` 下的本机日志，会话标题来自 `conversation_summaries.db`，上下文用量来自本机 `conversations` 数据库。可选的活动插件将临时会话标记写入 `~/Library/Caches/x-island/agy-activity`。

Kimi Code 的额度和当前已登录账号的套餐名称通过短时本机回环服务 `kimi web --json --no-open --host 127.0.0.1 --port 0` 只读获取，不发送提示词也不打开浏览器。会话执行状态、上下文占用与本地词元用量只读解析自 `$KIMI_CODE_HOME`（默认 `~/.kimi-code`）下的 `sessions/*/*/agents/main/wire.jsonl`、`state.json`、`config.toml` 及 `locks/sessions` 活跃锁文件。

## 第三方素材

任务完成音效的默认音量上限为 20%，可在设置中调整。提示音取当前系统音量与上限中的较小值，系统静音时也静音。上限设为 20% 时，系统音量 1%、10%、50% 分别对应提示音 1%、10%、20%。应用无法验证设定的上限时会跳过播放。音效为 Pixabay 用户 EdR 创作的 “8-bit Jump 001”。素材来源及许可信息见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
