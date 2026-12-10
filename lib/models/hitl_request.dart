/// Shared Human-in-the-Loop (HITL) request and response contracts used across
/// [TaskExecutor], [ActionHandler], [TelegramService], [InAppHitlService], and
/// [TaskQueueService].
enum HumanInputType {
  confirm,
  choice,
  text;

  static HumanInputType fromName(dynamic raw) {
    final normalized = raw?.toString().trim().toLowerCase() ?? '';
    switch (normalized) {
      case 'confirm':
      case 'confirmation':
      case 'boolean':
      case 'yes_no':
        return HumanInputType.confirm;
      case 'choice':
      case 'choices':
      case 'select':
      case 'options':
        return HumanInputType.choice;
      case 'text':
      case 'input':
      case 'free_text':
      default:
        return HumanInputType.text;
    }
  }
}

class HumanInputRequest {
  final String id;
  final String question;
  final HumanInputType inputType;
  final List<String> options;
  final bool includeScreenshot;
  final bool sensitive;
  final Duration timeout;
  final String? screenshotBase64;
  final String? taskTitle;
  final String? originChannel;

  HumanInputRequest({
    String? id,
    required this.question,
    this.inputType = HumanInputType.confirm,
    List<String> options = const [],
    this.includeScreenshot = false,
    this.sensitive = false,
    this.timeout = const Duration(minutes: 10),
    this.screenshotBase64,
    this.taskTitle,
    this.originChannel,
  })  : id = id ?? 'hitl_${DateTime.now().microsecondsSinceEpoch}',
        options = List.unmodifiable(
          options
              .map((o) => o.trim())
              .where((o) => o.isNotEmpty)
              .take(6),
        );

  HumanInputRequest copyWith({
    String? id,
    String? question,
    HumanInputType? inputType,
    List<String>? options,
    bool? includeScreenshot,
    bool? sensitive,
    Duration? timeout,
    String? screenshotBase64,
    bool clearScreenshot = false,
    String? taskTitle,
    String? originChannel,
  }) {
    return HumanInputRequest(
      id: id ?? this.id,
      question: question ?? this.question,
      inputType: inputType ?? this.inputType,
      options: options ?? this.options,
      includeScreenshot: includeScreenshot ?? this.includeScreenshot,
      sensitive: sensitive ?? this.sensitive,
      timeout: timeout ?? this.timeout,
      screenshotBase64: clearScreenshot
          ? null
          : (screenshotBase64 ?? this.screenshotBase64),
      taskTitle: taskTitle ?? this.taskTitle,
      originChannel: originChannel ?? this.originChannel,
    );
  }
}

class HumanInputResponse {
  final bool answered;
  final bool timedOut;
  final bool cancelled;
  final String? value;
  final bool? approved;
  final String? channel;
  final int? waitDurationMs;

  const HumanInputResponse({
    required this.answered,
    this.timedOut = false,
    this.cancelled = false,
    this.value,
    this.approved,
    this.channel,
    this.waitDurationMs,
  });

  factory HumanInputResponse.answeredValue(
    String value, {
    bool? approved,
    String? channel,
    int? waitDurationMs,
  }) {
    return HumanInputResponse(
      answered: true,
      value: value,
      approved: approved,
      channel: channel,
      waitDurationMs: waitDurationMs,
    );
  }

  factory HumanInputResponse.approvedChoice({
    required bool approved,
    String? value,
    String? channel,
    int? waitDurationMs,
  }) {
    return HumanInputResponse(
      answered: true,
      approved: approved,
      value: value ?? (approved ? 'APPROVED' : 'REJECTED'),
      channel: channel,
      waitDurationMs: waitDurationMs,
    );
  }

  factory HumanInputResponse.timedOut({
    String? channel,
    int? waitDurationMs,
  }) {
    return HumanInputResponse(
      answered: false,
      timedOut: true,
      channel: channel,
      waitDurationMs: waitDurationMs,
    );
  }

  factory HumanInputResponse.cancelled({
    String? channel,
    int? waitDurationMs,
  }) {
    return HumanInputResponse(
      answered: false,
      cancelled: true,
      channel: channel,
      waitDurationMs: waitDurationMs,
    );
  }

  /// Formats the human reply for injection back into the agent loop.
  /// When [redactSensitive] is true, avoids persisting plaintext secrets.
  String toPromptResult({bool redactSensitive = false}) {
    if (timedOut) {
      return 'HUMAN REPLY TIMEOUT: User did not respond in time — do not perform unconfirmed risky actions, wrap up safely.';
    }
    if (cancelled) {
      return 'Task cancelled by user.';
    }
    if (redactSensitive) {
      return 'HUMAN REPLY: [REDACTED sensitive input]';
    }
    final text = value?.trim() ?? '';
    if (approved != null) {
      if (text.isNotEmpty &&
          text.toUpperCase() != 'APPROVED' &&
          text.toUpperCase() != 'REJECTED') {
        return 'HUMAN REPLY: $text';
      }
      return approved! ? 'HUMAN REPLY: APPROVED' : 'HUMAN REPLY: REJECTED';
    }
    return 'HUMAN REPLY: $text';
  }
}

class HumanNotificationRequest {
  final String message;
  final bool includeScreenshot;
  final String? screenshotBase64;
  final String? taskTitle;

  const HumanNotificationRequest({
    required this.message,
    this.includeScreenshot = false,
    this.screenshotBase64,
    this.taskTitle,
  });
}

/// Callback signature used by [TaskExecutor] to yield the screen slot and
/// release wake/overlay locks while waiting on a [HumanInputRequest].
typedef HitlSuspendWaiter = Future<HumanInputResponse> Function(
  HumanInputRequest request,
  Future<HumanInputResponse> Function() waitFn,
);
