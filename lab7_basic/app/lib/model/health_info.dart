/// GET /api/health（protocol_app.md §3.1）。
class HealthInfo {
  final String mode;
  final String asrEngine;
  final String ttsEngine;
  final String llmEngine;
  final String llmUrl;
  final bool llmReused;
  final String protocolVersion;
  final int appPort;
  final int devicePort;
  final bool deviceEnabled;
  final int deviceCount;
  final double uptime;

  const HealthInfo({
    required this.mode,
    required this.asrEngine,
    required this.ttsEngine,
    required this.llmEngine,
    required this.llmUrl,
    required this.llmReused,
    required this.protocolVersion,
    required this.appPort,
    required this.devicePort,
    required this.deviceEnabled,
    required this.deviceCount,
    required this.uptime,
  });

  factory HealthInfo.fromJson(Map<String, dynamic> j) {
    final engines = (j['engines'] as Map?)?.cast<String, dynamic>() ?? const {};
    return HealthInfo(
      mode: j['mode']?.toString() ?? 'unknown',
      asrEngine: engines['asr']?.toString() ?? '-',
      ttsEngine: engines['tts']?.toString() ?? '-',
      llmEngine: engines['llm']?.toString() ?? '-',
      llmUrl: (j['llm_url'] ?? engines['llm_url'] ?? '').toString(),
      llmReused: engines['llm_reused'] == true,
      protocolVersion: j['protocol_version']?.toString() ?? '-',
      appPort: (j['app_port'] as num?)?.toInt() ?? 8776,
      devicePort: (j['device_port'] as num?)?.toInt() ?? 8775,
      deviceEnabled: j['device_enabled'] == true,
      deviceCount: (j['device_count'] as num?)?.toInt() ?? 0,
      uptime: (j['uptime'] as num?)?.toDouble() ?? 0,
    );
  }
}
