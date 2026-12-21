# Jarvis preview

Open the waveform in the home toolbar. Android uses the selected system speech recognition and synthesis services. Recognition services may process audio remotely. Wake filtering happens **after** recognition, not before audio capture. Pause from the screen or stop from the foreground service notification. No speaker authentication. Use trusted devices and engines only.

Examples:

- 贾维斯，运行中的任务
- 贾维斯，昨天聊的那个部署进度如何
- 贾维斯，定位数据库迁移
- 贾维斯，给测试跨端检索，增加一组回归测试
- 贾维斯，确认执行
- 贾维斯，取消

The first suggestion is a guess. Verify host, title, project, time and payload before confirming. A pending action expires after 90 seconds and is consumed once. Stop or cancel to discard. A queued receipt is not execution. If delivery fails check history before retrying. Mobile voice settings are persisted except the API key. Only use a trusted HTTPS model endpoint; model requests can contain private conversations.

Bridge history.search scans locally persisted message text in a worker, including T3 where available. Sources are excerpts with item ID, line and UTF-16 offset in the rendered message. This is not a complete replica of upstream history. The index refreshes on demand after 60 seconds. ChatGPT is a separate read-only lookup. Embeddings rerank candidates, not a persistent global vector database.

From app run dart tool/benchmark.dart with private local settings provisioned. Reads direct catalogs in memory, never sends a task. The scoped synthetic benchmark uses a six-character title fragment and a simulated clock 15 minutes after the thread timestamp. It measures local retrieval only, not voice, model or execution accuracy. No real conversations are shipped.

LiteLLM is optional. The request budget is 14,000 serialized UTF-8 bytes plus up to 512 generated tokens with headroom for templates. It is not a tokenizer measurement. Stable history precedes variable questions for prefix reuse. Cache stats appear only if reported by the model endpoint.
