class AgentAction {
  final String action;
  final Map<String, dynamic> params;
  final String response;

  AgentAction({
    required this.action,
    required this.params,
    required this.response,
  });

  factory AgentAction.fromJson(Map<String, dynamic> json) {
    return AgentAction(
      action: json['action'] as String? ?? 'general_query',
      params: json['params'] as Map<String, dynamic>? ?? {},
      response: json['response'] as String? ?? '',
    );
  }

  static const List<String> availableActions = [
    'open_app',
    'launch_package',
    'make_call',
    'send_sms',
    'send_email',
    'open_url',
    'search_contact',
    'create_contact',
    'set_alarm',
    'set_timer',
    'set_volume',
    'set_brightness',
    'toggle_wifi',
    'toggle_bluetooth',
    'set_ringer_mode',
    'set_dnd',
    'take_photo',
    'record_audio',
    'toggle_flashlight',
    'take_screenshot',
    'list_files',
    'read_file',
    'write_file',
    'delete_file',
    'query_media',
    'send_media',
    'deliver_media',
    'get_device_status',
    'get_location',
    'clipboard_read',
    'clipboard_write',
    'read_notifications',
    'read_sms',
    'read_call_log',
    'list_installed_apps',
    'read_screen',
    'run_adb_command',
    'execute_task',
    'general_query',
  ];
}
