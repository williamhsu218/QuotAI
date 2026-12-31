# QuotAI 3.0.22（85）

- Antigravity 只显示 Gemini 额度，不再显示第三方（Claude/GPT）额度。面板、菜单栏、小组件、额度提醒和历史图表都已同步调整。
- 只有 Gemini 一组额度时，面板改用与 Codex 相同的大数字显示。账号有独立的 Argon 周额度时仍会一并列出。
- 以前在菜单栏选择 Claude 额度的，会自动显示 Gemini。固定显示 Claude 额度的小组件需要重新选择一次。
- 没有独立的 Argon 额度时，不再定时查询模型列表，后台少启动命令行程序。

以前记录的第三方额度历史不再显示，满 30 天后自动清理。

支持 macOS 14 及以上版本，通用安装包适用于 Apple Silicon 和 Intel。使用 Apple Development 团队签名，尚未公证。
