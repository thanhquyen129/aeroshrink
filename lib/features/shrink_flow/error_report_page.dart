import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/aeroshrink_strings.dart';
import '../../platform/system_mailbox.dart';
import '../../theme/aeroshrink_palette.dart';
import '../batch_queue/batch_queue_repository.dart';
import '../bloat_radar/bloat_radar_controller.dart';
import 'error_report_draft.dart';

/// Returns true when this call owns the one-shot presentation.
Future<bool> openErrorReport({
  required BuildContext context,
  required BloatRadarController controller,
  required BatchQueueRepository repository,
  required Mailbox mailbox,
  required bool replace,
}) async {
  if (!controller.markErrorReportPresented()) return false;
  if (!context.mounted) return true;
  final strings = AeroShrinkStrings.of(context);
  final device = await mailbox.deviceSummary();
  if (!context.mounted) return true;
  final draft = await ErrorReportDraft.load(
    controller: controller,
    repository: repository,
    strings: strings,
    device: device,
    localeTag: strings.tag,
  );
  if (!context.mounted) return true;
  final route = MaterialPageRoute<void>(
    builder: (_) => ErrorReportPage(
      controller: controller,
      draft: draft,
      mailbox: mailbox,
    ),
  );
  if (replace) {
    await Navigator.of(context).pushReplacement(route);
  } else {
    await Navigator.of(context).push(route);
  }
  return true;
}

class ErrorReportPage extends StatefulWidget {
  const ErrorReportPage({
    required this.controller,
    required this.draft,
    required this.mailbox,
    super.key,
  });

  final BloatRadarController controller;
  final ErrorReportDraft draft;
  final Mailbox mailbox;

  @override
  State<ErrorReportPage> createState() => _ErrorReportPageState();
}

class _ErrorReportPageState extends State<ErrorReportPage> {
  bool _sending = false;

  String get _subject => widget.draft.subject.trim();

  String _body() {
    return ErrorReportDraft.clip(
      ErrorReportDraft.redact(
        '${widget.draft.codeBlock}\n\n${widget.draft.details}'.trim(),
      ),
      ErrorReportDraft.maxBodyChars,
    );
  }

  Future<void> _send() async {
    if (_sending) return;
    setState(() => _sending = true);
    final strings = AeroShrinkStrings.of(context);
    final opened = await widget.mailbox.openMailto(
      recipient: ErrorReportDraft.recipient,
      subject: _subject,
      body: _body(),
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (!opened) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          key: const Key('error-mail-fallback'),
          content: Text(strings.errMailUnavailable),
        ),
      );
      await _copy(showCopied: false);
    }
  }

  Future<void> _copy({required bool showCopied}) async {
    try {
      await Clipboard.setData(
        ClipboardData(
          text: '$_subject\n${ErrorReportDraft.recipient}\n${_body()}',
        ),
      ).timeout(const Duration(seconds: 2));
    } catch (_) {
      return;
    }
    if (!mounted || !showCopied) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AeroShrinkStrings.of(context).errMailCopied)),
    );
  }

  void _close() {
    widget.controller.dismissErrorReport();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AeroShrinkStrings.of(context);
    final palette = AeroShrinkPalette.of(context);
    final direction = strings.isRtl ? TextDirection.rtl : TextDirection.ltr;
    final labelStyle = TextStyle(color: palette.textSecondary, fontSize: 13);
    final valueStyle = TextStyle(color: palette.textPrimary, fontSize: 15);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _close();
      },
      child: Directionality(
        textDirection: direction,
        child: Scaffold(
          key: const Key('error-report-page'),
          backgroundColor: palette.scaffold,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            leading: IconButton(
              key: const Key('error-report-close'),
              tooltip: strings.close,
              onPressed: _close,
              icon: const Icon(Icons.arrow_back),
            ),
            title: Text(
              strings.errMailSubject,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 20, 24),
              children: [
                Text(
                  strings.errContactDeveloper,
                  key: const Key('error-report-headline'),
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 20),
                Text(strings.errMailRecipient, style: labelStyle),
                const SizedBox(height: 4),
                Text(
                  ErrorReportDraft.recipient,
                  key: const Key('error-mail-recipient'),
                  style: valueStyle,
                ),
                const SizedBox(height: 16),
                Text(strings.errMailTitleField, style: labelStyle),
                const SizedBox(height: 4),
                _ReadOnlyBlock(
                  text: _subject,
                  textKey: const Key('error-mail-subject'),
                  style: valueStyle,
                  palette: palette,
                  maxHeight: 72,
                ),
                const SizedBox(height: 16),
                Text(strings.errMailCode, style: labelStyle),
                const SizedBox(height: 4),
                _ReadOnlyBlock(
                  text: widget.draft.codeBlock,
                  textKey: const Key('error-mail-code'),
                  style: valueStyle,
                  palette: palette,
                  maxHeight: 160,
                ),
                const SizedBox(height: 16),
                Text(strings.errMailDetails, style: labelStyle),
                const SizedBox(height: 4),
                _ReadOnlyBlock(
                  text: widget.draft.details,
                  textKey: const Key('error-mail-details'),
                  style: valueStyle,
                  palette: palette,
                  maxHeight: 220,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  key: const Key('error-mail-send'),
                  onPressed: _sending ? null : _send,
                  child: Text(strings.errMailSend),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  key: const Key('error-mail-copy'),
                  onPressed: () => _copy(showCopied: true),
                  child: Text(strings.errMailCopy),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReadOnlyBlock extends StatelessWidget {
  const _ReadOnlyBlock({
    required this.text,
    required this.textKey,
    required this.style,
    required this.palette,
    required this.maxHeight,
  });

  final String text;
  final Key textKey;
  final TextStyle style;
  final AeroShrinkPalette palette;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.cardBorder),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Text(text, key: textKey, style: style),
        ),
      ),
    );
  }
}
