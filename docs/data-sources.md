# 数据来源与隐私

[返回项目首页](../README.md)

Codex、Antigravity 与 Claude Code 分别读取和呈现；一个来源不可用时，不借用另一个来源的数据。
订阅剩余额度和 Token 活跃度各自展示。Codex 用量来自账户接口，Claude Code 和 Antigravity 用量来自本机日志。

## Codex 与 Antigravity 额度

App 通过本机 `codex app-server --stdio` 的 `account/rateLimits/read` 读取 Codex
额度与套餐名称，不上传数据，也不保存登录令牌、账号 ID 或邮箱。最近一次成功的
Codex 额度、套餐名称与 Token 用量仅缓存在本机 Application Support 目录。
可选的 `account/usage/read` 失败或超时不影响额度读取；暂时缺失时保留最近缓存，
接口明确返回空用量时清除旧图表。Token 数据为账户接口统计，不代表本 App 产生的用量。

QuotAI 优先使用已登录的 Antigravity CLI 1.5.13 或更新版本。仅安装 CLI 即可启用。
QuotAI 在临时目录运行内置命令 `agy -p /usage --output-format json`，只接受零轮次、零 Token 的结构化额度报告。
CLI 明确提示需要登录时，QuotAI 暂停本次运行中的自动查询。请在 Antigravity CLI 登录后手动刷新，成功后按所选模式继续。
显示的额度归 CLI 当前账号。若要与桌面端对照，请确认两端登录的是同一个账号。
[Antigravity CLI 官方用法](https://antigravity.google/docs/cli/headless/) / [Google 的零模型额度说明](https://antigravity.google/docs/changelog?tab=cli#rel-cli-1.1.11)

额度报告包含独立的 Argon 额度时，才通过 `agy --output-format json models` 读取可用模型。额度报告包含套餐时直接使用，缺失时才通过本次查询的临时 `statusLine` 回调读取 `plan_tier`。
额度先更新。模型权限和套餐探测独立运行，成功后在内存中保留最多 60 分钟。普通手动刷新与自动查询都会复用有效信息。
如已更换账号或模型权限，可在 Antigravity 额度面板选择「更多 → 完整刷新 Antigravity」，立即重查额度，并补查额度报告缺少的模型和套餐信息。
CLI 文件、额度分组或报告的档位变化时会重新读取；额度查询失败时清除暂存信息。
回调只交付套餐字段，查询结束后清理临时文件。CLI 的额度报告未提供账号标识。
[官方模型说明](https://antigravity.google/docs/models) / [Status line 文档](https://antigravity.google/docs/cli/statusline)

CLI 缺失或版本低于 1.5.13 时，QuotAI 提示安装或更新 CLI，不再连接 Antigravity 桌面端的本机 language-server，
也不读取其进程参数或调用未公开的内部接口。

从 3.0.22 起只显示 Gemini 系列额度。CLI 报告中的第三方（Claude/GPT）额度在解析时丢弃，不进入面板、菜单栏、小组件、提醒或历史。
以前在菜单栏选择第三方额度的，改为显示 Gemini，已保存的选择不改写。固定显示第三方额度的小组件会提示所选额度不可用，需重新选择。
以前记录的第三方历史不再显示，也不主动删除，满 30 天后按保留期限清理。

Argon 模型权限只依据 CLI 模型列表判断，不按模型版本或套餐名称推测，也不把额度池存在或剩余百分比当作使用权限。
额度为零仍显示该组、0% 与重置时间。
整个额度请求失败时清除旧快照，菜单栏显示 `--`。CLI 的模型信息只用于当前显示，不改写已保存的选择。

2026-10-23 在 Antigravity 2.25.0 核实：付费 Pro 可用 Gemini 4 Argon，独立额度桶为
`gemini-argon-wtu-weekly`，只含 `weekly` 周期；面板和菜单栏按该池的比例、重置时间显示，
不补出 5 小时额度，也不与 Gemini 相加。Argon 权限未知时保留选择、隐藏数字，
明确无权限时不显示该标签；耗尽时保留 0% 和重置时间。
官方接口说明 Ultra 的 Argon 并入较大的 Gemini 额度池，因此仅在实际返回独立池时显示 Argon 标签，
不根据模型存在或套餐名虚构独立额度。模型权限以实际账号响应为准，公开可用范围参考
[官方模型说明](https://antigravity.google/docs/models)。

从 Finder 启动时，App 会保留已有的 `HTTP_PROXY`、`HTTPS_PROXY`、`ALL_PROXY`、
`CODEX_CA_CERTIFICATE` 和 `SSL_CERT_FILE`，并在未设置代理环境变量时读取 macOS
系统的 HTTP、HTTPS 或 SOCKS 代理，再传给 `codex app-server`。代理地址和证书路径
不会写入日志。

App 会优先尝试 ChatGPT／Codex 桌面版内置的 Codex 命令，兼容新的
`Contents/Resources/codex-cli/bin/codex` 和旧的 `Contents/Resources/codex` 路径，
再尝试本机 Codex CLI 与 PATH 中的 Codex，并选择首个能够返回额度的版本。
桌面版命令不依赖终端的 Node 环境；设置中手动指定的路径仍为唯一候选。
额度仅适用于 ChatGPT Codex 登录；API Key 登录不包含 ChatGPT
订阅额度。若本机所有 Codex 版本都不支持 `account/rateLimits/read`，App 会提示更新
ChatGPT 或 Codex CLI。

本项目面向个人本机使用，构建脚本采用无开发者账号签名的本地构建方式，不需要 Apple Developer Program。

## 当前显示范围

- **Codex**：订阅额度、套餐、重置卡与账户 Token 图表。Token 图表来自账户接口，不扫描本地对话。
- **Antigravity**：实时额度显示 Gemini；接口返回独立的 Argon 额度时一并列出，菜单栏显示选定的一组。
  面板另显示 Antigravity IDE 和 CLI 本机会话合计的 Token 活跃度。
- **Claude Code**：点击刷新执行官方本机 `claude -p /usage --output-format json`，查询 Pro/Max 的 5h、7d，换算为剩余百分比与按系统时区显示的重置时间。无需等待会话回调或固定会话。
  查询时间是本机完成时间，官方输出未提供源采样时间和账号标识，不表示持续实时监控。
  缓存载入、超过 30 分钟或失败时，旧结果灰显并提示刷新；到各窗口重置时间后隐藏数字。
  缺少窗口、没有有效重置时间或重置已过时，该窗口不显示数字，其余有效窗口独立显示。
  两个窗口都没有有效重置时间时，记录本次空结果并清除旧数字，不作为格式错误。
  不补旧值，不推算为 100%。套餐通过官方 `claude auth status --json` 读取并独立缓存。
  面板另显示 Claude Code 本机会话的 Token 活跃度。

## 本机会话 Token 活跃度

- Claude Code 读取 `~/.claude/projects` 的 JSONL；如果 App 进程配置了 `CLAUDE_CONFIG_DIR`，则使用其 `projects` 目录。
  统计消息的输入、输出、缓存读取和缓存创建 Token。同一消息的流式更新按 ID 合并，重复的较早记录不会覆盖已收到的较大累计数。
- Antigravity 读取 `~/.gemini/antigravity`、`~/.gemini/antigravity-cli` 和 `~/.antigravity-ide` 下的日志及会话 JSON／JSONL。
  优先使用记录自带的总数。需要合计时，按日志格式区分已包含在输入中的缓存和单独记录的缓存。

应用启动时和之后每 15 分钟在后台扫描已启用的来源，低电量模式下每 60 分钟一次。打开面板或切换来源时立即刷新，面板打开期间每分钟检查更新。
日志的大小、修改时间、时区和解析规则都没变时会跳过读取。变长的大日志只读新增部分。开头或上次读到的位置对不上时，完整重读。
Antigravity 的主记录和分片按会话、步骤和时间去重。不同会话即使步骤和时间相同也分别计数。
分片按大小切开，首尾可能只有半条记录。对应的主记录存在时，以主记录为准，不标记为数据不完整。
图表按本机时区显示最近 18 周，归档记录沿用采集时的日期。累计值和连续天数包含本机当前日志与已归档的历史用量。
原始记录只在内存中解析。本机 Application Support 的 `QuotAI/Insights/token-activity-v1.json` 以 0600 权限原子写入，
只保存文件路径与消息或记录标识的 SHA-256 摘要、文件大小和修改时间、读取位置及其校验值、按日 Token 计数与归档状态。
3.0.18 及更早版本不能读取新格式。首次升级时，原文件另存为 `token-activity-v1.json.previous`，退回旧版前可手动换回。
退回后再次升级时，如果旧台账已有变化，另存为 `token-activity-v1.json.previous.2` 并依次编号，最多保留 9 份。无法保留原文件时暂停迁移并提示数据不完整。清空台账时一并删除备份。
旧版归档的 Antigravity 用量可能含重复副本，且原日志已删除。累计值含此类估算时显示「≈」。
会话文件正在重写或已损坏，无法读到有效用量时，保留上次成功的统计并标记数据不完整。此时若缺少今日记录，显示 `--`。文件恢复后重新统计。
正常扫描中确认会话文件已删除时，已记录的用量会保留在归档中。文件恢复或同一 Claude 消息出现在多个日志时，避免重复计数。
「设置 → 提醒与组件 → Token 历史」可清空归档，仍在磁盘上的会话会按当前日志重新统计。首次扫描之前已删除的会话无法恢复。

## Claude Code 查询与隐私

本机 CLI 2.1.285、2.1.287、2.1.346 已实测 `/usage` 在 `-p` 模式下返回 `num_turns=0`、`total_cost_usd=0`、空 `modelUsage`。
2.1.346 起，窗口行在用量和重置时间之间增加进度（如 `3m of 5h`、`day 3 of 7`）。QuotAI 不读取这一段，只在其后紧跟重置时间时接受。
这是官方 CLI 内置命令，额度位于 JSON 的文字 `result`；不是独立的第三方订阅额度 HTTP API。
格式变化、非零轮次/费用/Token、登录或网络失败时明确提示，不从模型回复估算额度。
依据：[官方命令](https://code.claude.com/docs/en/commands)、[非交互模式](https://code.claude.com/docs/en/headless)。

查询在空临时目录运行，禁用 hooks、MCP 和工具，不持久化会话。默认每次手动刷新调用一次；用户可在「设置 → 数据源」开启 15/30/60 分钟查询，
最多 20 秒，支持取消与并发保护；启动只载入额度缓存，后台其他来源刷新不查询 Claude 额度。
首次启用与后续启动读取一次 `claude auth status --json`，手动或用户启用的定时刷新前同步更新套餐，最长等待 5 秒。
当它明确返回 `loggedIn: false` 时，本次不再调用 `/usage`。登录检查或 `/usage` 明确要求登录时，本次运行暂停 Claude 自动查询，旧额度按历史结果显示。
登录后手动刷新成功即恢复原调度。套餐未知、命令超时或一般查询错误不触发登录暂停。
此命令不生成模型回复；仅接受已登录的官方 claude.ai 订阅，显示其报告的 Pro、Max、Team 或 Enterprise。
Max 不附加未经报告的 5x/20x 档位。退出登录、API 登录或未知套餐会清除旧名称；
命令暂时失败时保留缓存，套餐徽标提示其为缓存。Claude 的套餐映射与 OpenAI 独立。
额度查询由 Claude CLI 自行使用现有登录，
不调用未公开 OAuth 接口。原始输出只在内存中解析，大小受限；stderr 不保存。

本机 Application Support 的 `claude-usage-query-v1.json` 只保存白名单额度窗口和查询完成时间，
使用 0600 权限与原子替换；成功查询也可记录没有有效窗口的空结果。失败保留旧结果，清除或停用时取消查询并拒绝迟到结果。
套餐另存于 `claude-subscription-v1.json`，只含格式版本与白名单套餐标识，使用 0600 权限与原子替换；
不保存 auth status 的原始输出、邮箱或账号标识。点击“清除查询缓存”删除额度与套餐这两个缓存，
并取消未完成查询，不清除 Claude 会话、登录或旧恢复记录。

## 旧版本升级与数据保留

2.0.14 安装过 Claude Code 状态栏桥接的用户，升级时会进行一次兼容恢复：

- 仅在当前 `statusLine` 命令精确匹配 QuotAI 生成的桥接命令、且有可用恢复记录时，
  备份当前配置并恢复之前的 `statusLine`；之前没有该项时移除桥接项。
- 支持默认 `~/.claude/settings.json` 和 `CLAUDE_CONFIG_DIR`。用户已自行修改的状态栏命令不会被替换；
  配置或恢复记录不可读、恢复期间配置变化时保留原状。
- 已打开终端若仍调用 `QuotAI --claude-statusline`，仅转交给之前的状态栏命令以保持输出，
  不再保存额度报告。迁移记录和配置备份保留。
- 旧 Antigravity Token 缓存和 Claude 额度缓存不再读取，也不自动删除；它们不是当前数据源。

2.1.1 同样停止 v2 状态栏采集，仅在配置仍由 QuotAI 持有时恢复原配置。冲突则保留用户配置并提示；旧报告与备份不删除，也不用于当前展示。新查询不会安装或改写状态栏命令。
当前版本的验证状态见[3.0.3 版本说明](../Design/release-notes-3.0.3.md)。

Codex、Antigravity 与 Claude Code 分别保存自动查询间隔。Codex 默认每 15 分钟，可改为 1、5 或 10 分钟；已手动选过间隔的用户升级后保持原设置。Antigravity 默认每 15 分钟，自动轮询间隔至少为 15 分钟。
在「设置 → 数据源」将 Antigravity 设为「仅手动刷新」后，启动和定时任务都不会读取 Antigravity 额度，切换时会取消在途自动查询。
菜单栏右键的刷新项标明菜单栏当前来源，额度面板的刷新按钮对应当前展开的来源，两处选择相互独立。指定来源不再可用时取消这次刷新。
「设置 → 数据源」中每个来源的刷新按钮仅查询该来源。「刷新全部」查询所有可见来源，包括标出的仅手动刷新或等待登录的来源。
刷新间隔的改动会让对应的自动查询重新计时。

Codex 或 Claude Code 查到新额度但保存本地额度缓存失败时，会提示「已更新 · 缓存未保存」。当前读数仍按查询时间显示。
「更多 → 重试保存缓存」仅将内存中的读数写入本地，不会重新查询来源。退出前若仍未写入，下次启动可能只能读取旧缓存。


## 可选功能的本机数据

- 提醒只处理本次成功查询的非历史结果；启动、开启提醒或更改阈值时重新建立基线。低额度跨越阈值时通知一次，恢复后才重新布防；重置提醒必须由新响应确认下一重置窗口。
- 历史记录仅保存来源/额度组/窗口、查询时间、剩余百分比及重置时间，不保存账号标识或原始响应。权限 0600；新记录追加到 `quota-history-v1.journal`，约每 500 条合并一次并原子写入 JSON；最多 30 天或 12,000 条，关闭记录保留已有数据，清空需二次确认。
- 小组件只读取 App Group 的最小快照，包含已启用来源各额度组的窗口、剩余百分比和时间，供每个组件独立选择；配置由 WidgetKit 保存。扩展不运行 CLI 或访问额度网络接口。到重置时间隐藏旧百分比；超过 30 分钟或缓存结果灰显。不开启共享时不创建快照，关闭后清空已有快照；已选额度缺失时提示不可用，不自动替换成其他额度。
- 更新仅访问配置的 HTTPS GitHub 源；Ed25519 公钥在应用内，项目私钥仅在发布机器钥匙串。额度、历史和账号信息不加入更新请求。
