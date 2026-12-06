import '../../core/generated/batch_queue_api.g.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../../platform/system_mailbox.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import '../batch_queue/batch_queue_repository.dart';

class ErrorReportDraft {
  const ErrorReportDraft({
    required this.subject,
    required this.codeBlock,
    required this.details,
  });

  static const recipient = 'nguyenthanhbinh110812@gmail.com';
  static const maxBodyChars = 3200;

  final String subject;
  final String codeBlock;
  final String details;

  String mailBody() {
    final combined = '$codeBlock\n\n$details'.trim();
    return clip(redact(combined), maxBodyChars);
  }

  static String redact(String raw) {
    final withoutFiles = raw.replaceAll(
      RegExp(r'(?:/data/user/\d+|/storage/emulated/\d+|/var/mobile|/private/var)[^\s]*'),
      '[path]',
    );
    return withoutFiles.replaceAllMapped(RegExp(r'content://\S+'), (match) {
      final value = match.group(0) ?? '';
      final id = value.split('/').where((part) => part.isNotEmpty).last;
      return 'content://…/$id';
    });
  }

  static String clip(String raw, int maxChars) {
    if (raw.length <= maxChars) return raw;
    return '${raw.substring(0, maxChars - 1)}…';
  }

  static Future<ErrorReportDraft> load({
    required BloatRadarController controller,
    required BatchQueueRepository repository,
    required AeroShrinkStrings strings,
    required DeviceSummary device,
    required String localeTag,
  }) async {
    BatchItemSnapshot? failed;
    final jobId = controller.trackedJobId;
    if (jobId != null) {
      try {
        final rows = await repository.refreshJobItems(jobId);
        for (final row in rows) {
          if (row.status == BatchItemStatus.failed) {
            failed = row;
            break;
          }
        }
      } catch (_) {
        failed = null;
      }
    }
    final code = failed?.errorCode.name ?? controller.activeFaultKey ?? 'unknown';
    final engineMessage = failed?.errorMessage ?? controller.activeRawFault ?? '';
    final percent = controller.reportedFaultPercent;
    final media = failed?.mediaType.name ?? '';
    final bytes = failed?.originalSizeBytes;
    final details = StringBuffer()
      ..writeln('version: ${device.version}')
      ..writeln('os: ${device.os}')
      ..writeln('model: ${device.model}')
      ..writeln('locale: $localeTag')
      ..writeln('step: ${percent == null ? 'n/a' : '$percent%'}')
      ..writeln('media: ${media.isEmpty ? 'n/a' : media}')
      ..writeln('originalBytes: ${bytes ?? 0}')
      ..write('message: $engineMessage');
    return ErrorReportDraft(
      subject: strings.errMailSubject,
      codeBlock: clip(redact('$code\n$engineMessage'.trim()), 1200),
      details: clip(redact(details.toString()), 1800),
    );
  }
}
