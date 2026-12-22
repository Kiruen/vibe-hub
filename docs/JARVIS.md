# Jarvis preview

Open the waveform in the home toolbar. The session continues when the Jarvis screen is closed or Android is switched to another app. The optional draggable system overlay shows the last transcript, recognition status, reply and confirmation controls. Grant the overlay permission in settings. Start while the app is visible; Android may stop the microphone service on force-stop or task removal. Pause from the screen, overlay or notification.

Automatic ASR prefers Aliyun NLS and falls back to the selected system service after connection retries. NLS streams 16 kHz PCM from a microphone foreground service and obtains short-lived credentials from an authenticated Bridge. Recognition feedback shows the raw transcript, wake filtering result and counters. Wake filtering occurs after recognition. Use trusted engines and devices.

Examples:

- 贾维斯，运行中的任务
- 贾维斯，昨天聊的那个部署进度如何
- 贾维斯，定位数据库迁移
- 贾维斯，给测试跨端检索，增加一组回归测试
- 贾维斯，确认执行
- 贾维斯，取消

The first suggestion is a guess. Verify host, title, project, time and payload before confirming. A pending action expires after 90 seconds and is consumed once. Stop or cancel to discard. A queued receipt is not execution. If delivery fails check history before retrying. Mobile voice settings are persisted except the API key. Only use a trusted HTTPS model endpoint; model requests can contain private conversations.

Bridge history.search scans locally persisted message text in a worker, including T3 where available. Sources contain item ID, line and UTF-16 offset in the rendered message. The index refreshes on demand after 60 seconds. ChatGPT is a separate read-only lookup.

history.index and history.semantic provide an incremental persistent vector index. The worker embeds conversation titles and previews first, followed by user messages and assistant message chunks. Its private SQLite cache stores vectors and content fingerprints and reuses identical content across conversations. Bridge refreshes the index automatically every minute, retries transient failures and gives active search requests priority between batches. The return value reports indexed and total counts. Lexical lookup works during construction. Create an empty jarvis-index.pause file in the Bridge Codex data directory to pause new embedding batches. Remove it to resume.

Jarvis combines title, lexical and semantic candidates by their ranked evidence. It handles explicit machine and relative time constraints before ranking. Strong title matches follow the deterministic path, and ambiguous results may use the configured model for selection. Supported voice commands include checking a host's model list, projects, quota and index progress, viewing the selected thread's model, changes and questions, adding labels or notes, renaming, hiding, pinning, sending, branching, interrupting and handing off a thread. Mutating operations require the existing confirmation flow.

From app run dart tool/benchmark.dart with private local settings provisioned. Reads direct catalogs in memory, never sends a task. The scoped synthetic benchmark uses a six-character title fragment and a simulated clock 15 minutes after the thread timestamp. It measures local retrieval only, not voice, model or execution accuracy. No real conversations are shipped.

LiteLLM is optional. The request budget is 14,000 serialized UTF-8 bytes plus up to 512 generated tokens with headroom for templates. It is not a tokenizer measurement. Stable history precedes variable questions for prefix reuse. Cache stats appear only if reported by the model endpoint.

The Bridge may provide a private jarvis-model.json containing base (OpenAI-compatible /v1 URL), model, and embedding. The mobile client discovers this configuration and routes model requests through the authenticated Bridge. The private jarvis-nls.json contains the NLS project and token refresh configuration. Only short-lived token data is returned to the client. Keep both files outside the repository. Run node app/tool/jarvis_benchmark.mjs 6 from the repository root to measure model candidate selection against sampled conversation titles without modifying conversations.
