import '../utils/json_helpers.dart';

enum ToolSafetyLevel {
  safe,
  confirmOverwriteOutsideWorkspace,
  confirmDestructive,
  confirmExternalSend,
}

enum TaskOriginChannel {
  homeChat,
  telegram,
  overlay,
  routineManual,
  routineAutomated;

  String get label {
    switch (this) {
      case TaskOriginChannel.homeChat:
        return 'In-App Chat';
      case TaskOriginChannel.telegram:
        return 'Telegram';
      case TaskOriginChannel.overlay:
        return 'Floating Overlay';
      case TaskOriginChannel.routineManual:
      case TaskOriginChannel.routineAutomated:
        return 'Autonomous Routine';
    }
  }

  bool get isInteractiveUserOrigin => this != TaskOriginChannel.routineAutomated;
}

class TaskOriginContext {
  final TaskOriginChannel channel;
  final bool canDeliverMediaBack;
  final String? telegramChatId;
  final String? routineName;

  const TaskOriginContext({
    required this.channel,
    this.canDeliverMediaBack = true,
    this.telegramChatId,
    this.routineName,
  });

  factory TaskOriginContext.homeChat() => const TaskOriginContext(
        channel: TaskOriginChannel.homeChat,
        canDeliverMediaBack: true,
      );

  factory TaskOriginContext.telegram({String? chatId}) => TaskOriginContext(
        channel: TaskOriginChannel.telegram,
        canDeliverMediaBack: true,
        telegramChatId: chatId,
      );

  factory TaskOriginContext.overlay() => const TaskOriginContext(
        channel: TaskOriginChannel.overlay,
        canDeliverMediaBack: true,
      );

  factory TaskOriginContext.routine({
    required bool isManual,
    bool allowTelegramMedia = false,
    String? routineName,
  }) =>
      TaskOriginContext(
        channel: isManual
            ? TaskOriginChannel.routineManual
            : TaskOriginChannel.routineAutomated,
        canDeliverMediaBack: isManual || allowTelegramMedia,
        routineName: routineName,
      );

  String get channelLabel => channel.label;
}

class TaskAttachment {
  final String id;
  final String path;
  final String fileName;
  final String mediaType; // 'photo' | 'video' | 'audio' | 'document'
  final String? mimeType;
  final String? caption;
  final String? sourceTool;
  final String? base64Data;
  final bool deliveredLive;

  TaskAttachment({
    String? id,
    required this.path,
    required this.fileName,
    required this.mediaType,
    this.mimeType,
    this.caption,
    this.sourceTool,
    this.base64Data,
    this.deliveredLive = false,
  }) : id = id ?? 'att_${DateTime.now().microsecondsSinceEpoch}';

  TaskAttachment copyWith({
    String? id,
    String? path,
    String? fileName,
    String? mediaType,
    String? mimeType,
    String? caption,
    String? sourceTool,
    String? base64Data,
    bool? deliveredLive,
  }) {
    return TaskAttachment(
      id: id ?? this.id,
      path: path ?? this.path,
      fileName: fileName ?? this.fileName,
      mediaType: mediaType ?? this.mediaType,
      mimeType: mimeType ?? this.mimeType,
      caption: caption ?? this.caption,
      sourceTool: sourceTool ?? this.sourceTool,
      base64Data: base64Data ?? this.base64Data,
      deliveredLive: deliveredLive ?? this.deliveredLive,
    );
  }

  Map<String, dynamic> toJson({bool includeBase64 = true}) => {
        'id': id,
        'path': path,
        'file_name': fileName,
        'media_type': mediaType,
        if (mimeType != null) 'mime_type': mimeType,
        if (caption != null) 'caption': caption,
        if (sourceTool != null) 'source_tool': sourceTool,
        if (includeBase64 && base64Data != null) 'base64': base64Data,
        'delivered_live': deliveredLive,
      };

  factory TaskAttachment.fromJson(Map<String, dynamic> json) {
    return TaskAttachment(
      id: JsonHelpers.asOptionalText(json['id']),
      path: JsonHelpers.asString(json['path'] ?? json['file_path']) ?? '',
      fileName:
          JsonHelpers.asOptionalText(json['file_name']) ?? 'attachment',
      mediaType:
          JsonHelpers.asOptionalText(json['media_type']) ?? 'document',
      mimeType: JsonHelpers.asOptionalText(json['mime_type']),
      caption: JsonHelpers.asOptionalText(json['caption']),
      sourceTool: JsonHelpers.asOptionalText(json['source_tool']),
      base64Data: JsonHelpers.asOptionalText(json['base64']),
      deliveredLive:
          JsonHelpers.asBool(json['delivered_live'], fallback: false),
    );
  }
}

class TaskExecutionResult {
  final String summaryText;
  final List<TaskAttachment> attachments;
  final bool usedDynamicTools;

  const TaskExecutionResult({
    required this.summaryText,
    this.attachments = const [],
    this.usedDynamicTools = false,
  });
}

class AgentToolResult {
  final bool success;
  final String message;
  final Map<String, dynamic> data;
  final TaskAttachment? attachment;
  final bool isDynamic;

  const AgentToolResult({
    required this.success,
    required this.message,
    this.data = const {},
    this.attachment,
    this.isDynamic = true,
  });
}

class AgentToolDefinition {
  final String name;
  final String category;
  final String paramsSchema;
  final String description;
  final bool allowSingleStep;
  final bool allowInTaskLoop;
  final bool isDynamic;
  final ToolSafetyLevel safetyLevel;

  const AgentToolDefinition({
    required this.name,
    required this.category,
    required this.paramsSchema,
    required this.description,
    this.allowSingleStep = true,
    this.allowInTaskLoop = true,
    this.isDynamic = true,
    this.safetyLevel = ToolSafetyLevel.safe,
  });

  String toPromptLine() => '- $name: $paramsSchema - $description';
}
