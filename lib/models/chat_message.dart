import 'agent_tool.dart';

class ChatMessage {
  final String role; // 'user' or 'assistant'
  final String content;
  final DateTime timestamp;
  final AgentActionResult? actionResult;
  final String? personaName;

  ChatMessage({
    required this.role,
    required this.content,
    DateTime? timestamp,
    this.actionResult,
    this.personaName,
  }) : timestamp = timestamp ?? DateTime.now();

  bool get isUser => role == 'user';

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        'timestamp': timestamp.toIso8601String(),
        'actionResult': actionResult?.toJson(),
        if (personaName != null && personaName!.isNotEmpty)
          'personaName': personaName,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        role: json['role'] as String,
        content: json['content'] as String,
        timestamp: DateTime.parse(json['timestamp'] as String),
        actionResult: json['actionResult'] != null
            ? AgentActionResult.fromJson(json['actionResult'] as Map<String, dynamic>)
            : null,
        personaName: json['personaName'] as String?,
      );
}

class AgentActionResult {
  final String actionType;
  final bool success;
  final String? details;
  final Map<String, dynamic>? metadata;

  AgentActionResult({
    required this.actionType,
    required this.success,
    this.details,
    this.metadata,
  });

  List<TaskAttachment> get attachments {
    final meta = metadata;
    if (meta == null) return const [];
    final list = <TaskAttachment>[];
    final rawList = meta['attachments'];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          list.add(TaskAttachment.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    if (list.isEmpty) {
      final path = meta['file_path']?.toString() ?? '';
      final b64 = meta['base64']?.toString() ?? '';
      final mediaType = meta['media_type']?.toString() ?? '';
      if (path.isNotEmpty || b64.isNotEmpty) {
        list.add(
          TaskAttachment(
            path: path,
            fileName: meta['file_name']?.toString() ??
                (mediaType == 'screenshot' ? 'screenshot.jpg' : 'attachment'),
            mediaType: mediaType == 'screenshot' ? 'photo' : (mediaType.isEmpty ? 'document' : mediaType),
            mimeType: meta['mime_type']?.toString(),
            base64Data: b64.isNotEmpty ? b64 : null,
          ),
        );
      }
    }
    return list;
  }

  Map<String, dynamic> toJson() => {
        'actionType': actionType,
        'success': success,
        'details': details,
        if (metadata != null) 'metadata': metadata,
      };

  factory AgentActionResult.fromJson(Map<String, dynamic> json) => AgentActionResult(
        actionType: json['actionType'] as String,
        success: json['success'] as bool,
        details: json['details'] as String?,
        metadata: json['metadata'] is Map
            ? Map<String, dynamic>.from(json['metadata'] as Map)
            : null,
      );
}
