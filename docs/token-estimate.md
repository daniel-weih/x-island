# 词元统计与费率来源

## 用量统计

- 顶部「今日」合计已启用的 Codex、AGY 与 Kimi Code 本机调用日志的当日词元。
- 用量图按本地日期或小时汇总，按已启用 CLI 的顺序区分柱体样式：单 CLI 为实心，双 CLI 为实心与空心，三 CLI 依次为实心（Codex）、斜纹（Antigravity）与空心（Kimi Code）。
- Codex 今日用量使用本机记录，历史日用量结合账户汇总和本机记录。
- AGY 从本机会话日志读取输入、缓存命中和输出词元。
- Kimi Code 从本机 `wire.jsonl` 读取主 Agent 的输入、缓存读取、缓存写入和输出词元。
- Codex 会话的累计词元来自会话日志。明细中的输入包含缓存输入，输出包含推理词元。调用的重复通知只计一次。
- Codex 账户卡片按当前登录账号返回的额度周期显示剩余比例和重置时间。

## 模型费率

模型信息页展示每百万普通输入、缓存命中和输出词元的美元价格。OpenAI 采用短上下文标准费率，Gemini 采用付费档标准费率。内置价格带核验日期，本地配置按设定周期刷新价格、模型目录和 AA 评分。 [OpenAI 官方定价](https://developers.openai.com/api/docs/pricing) · [Gemini 官方定价](https://aistudio.google.com/docs/pricing)
