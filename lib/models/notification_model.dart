/// Where the NC behind an nc_* notification stands TODAY, and what this reader
/// still has to do about it — worked out by the server for every row it lists
/// (server/utils/notificationNc.js), only drawn here. The stored title/message
/// were written when the event happened, so on their own they keep asking for a
/// response that has been given since.
class NotificationNc {
  final String ncId;
  final String status; // Raised | Response Submitted | Verification | Closed
  final String statusLabel;
  final String heading;
  final String checkpoint;
  final String auditTitle;
  final String place;
  final String note;
  final String? action; // "respond" | "review" | null
  final DateTime? targetDate;
  final DateTime? completionDate;
  final bool isOverdue;

  const NotificationNc({
    required this.ncId,
    required this.status,
    required this.statusLabel,
    required this.heading,
    required this.checkpoint,
    required this.auditTitle,
    required this.place,
    required this.note,
    this.action,
    this.targetDate,
    this.completionDate,
    this.isOverdue = false,
  });

  factory NotificationNc.fromJson(Map<String, dynamic> json) {
    String text(String key) => json[key]?.toString() ?? '';
    return NotificationNc(
      ncId: text('ncId'),
      status: text('status'),
      statusLabel: text('statusLabel').isEmpty ? text('status') : text('statusLabel'),
      heading: text('heading'),
      checkpoint: text('checkpoint'),
      auditTitle: text('auditTitle'),
      place: text('place'),
      note: text('note'),
      action: json['action']?.toString(),
      targetDate: DateTime.tryParse(text('targetDate')),
      completionDate: DateTime.tryParse(text('completionDate')),
      isOverdue: json['isOverdue'] == true,
    );
  }
}

class NotificationModel {
  final String id;
  final String title;
  final String message;
  final String type;
  final bool isRead;
  final DateTime? createdAt;
  // What this notification is about — an audit id for every "audit_*"
  // type, an NC id for every "nc_*" type (see server/services/notification
  // .service.js's callers in audit.controller.js/nc.controller.js). Lets
  // tapping a notification jump straight to the thing it's about instead
  // of just marking it read (see notifications_screen.dart).
  final String? referenceId;

  /// Null for anything that is not about an NC, for an NC that no longer exists
  /// and for a live (socket) event, which carries only its own text.
  final NotificationNc? nc;

  /// The status TODAY of the audit / ticket an audit_* / ticket_* row is about
  /// (`state` from the server); null for the rest and for a live event.
  final String? recordStatus;

  const NotificationModel({
    required this.id,
    required this.title,
    required this.message,
    required this.type,
    required this.isRead,
    this.createdAt,
    this.referenceId,
    this.nc,
    this.recordStatus,
  });

  factory NotificationModel.fromJson(Map<String, dynamic> json) {
    final ref = json['referenceId'];
    final nc = json['nc'];
    final state = json['state'];
    return NotificationModel(
      id: (json['_id'] ?? json['id'] ?? '').toString(),
      title: json['title']?.toString() ?? '',
      message: json['message']?.toString() ?? '',
      type: json['type']?.toString() ?? 'general',
      isRead: json['isRead'] as bool? ?? false,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
      referenceId: (ref is Map ? ref['_id'] : ref)?.toString(),
      nc: nc is Map ? NotificationNc.fromJson(Map<String, dynamic>.from(nc)) : null,
      recordStatus: state is Map ? state['status']?.toString() : null,
    );
  }

  NotificationModel markRead() => NotificationModel(
        id: id,
        title: title,
        message: message,
        type: type,
        isRead: true,
        createdAt: createdAt,
        referenceId: referenceId,
        nc: nc,
        recordStatus: recordStatus,
      );
}
