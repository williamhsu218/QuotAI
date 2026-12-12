# QuotAI 3.0.18（81）

- 修复 Claude CLI 升级到 2.1.346 后，Claude Code 额度每次刷新都提示「Claude /usage 返回了不支持的格式」的问题。新版 CLI 在用量和重置时间之间加了一段窗口进度（如 `3m of 5h`、`day 3 of 7`），QuotAI 现在会跳过这一段，照常读取 5h 和 7d 额度。
- 用量百分比和重置时间仍严格校验。重置时间缺失或写法变化时依旧明确报错，不会显示推测的额度。

通用安装包支持 Apple Silicon 和 Intel，最低系统版本为 macOS 14。安装包使用 Apple Development 团队签名，尚未公证。
