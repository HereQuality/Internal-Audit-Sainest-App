import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/snackbar.dart';
import '../../models/nc_model.dart';
import '../../providers/auth_provider.dart';
import '../../providers/dashboard_provider.dart';
import '../../providers/nc_provider.dart';
import '../../widgets/nc_details_header.dart';
import '../../widgets/photo_picker_sheet.dart';
import '../../widgets/photo_viewer.dart';
import 'nc_review_screen.dart';

/// Auditee: submit the 4-field corrective-action response — mirrors the
/// web app's Auditee.jsx RespondModal exactly (same field order, same
/// required-all-four rule, optional photo evidence). Shows the auditor's
/// last rejection remark up top if this is a resubmission
/// (nc.reopenCount > 0), same as the web modal.
class NcResponseScreen extends StatefulWidget {
  final NcModel nc;

  const NcResponseScreen({super.key, required this.nc});

  @override
  State<NcResponseScreen> createState() => _NcResponseScreenState();
}

const _fields = [
  ('correctionAction', 'Correction', 'What immediate action was taken to fix this?'),
  ('rootCause', 'Root Cause', 'Why did this happen in the first place?'),
  ('correctiveAction', 'Corrective Action', "What's being done to resolve this specific finding?"),
  ('preventiveAction', 'Preventive Action', 'What will stop this from recurring?'),
];

class _NcResponseScreenState extends State<NcResponseScreen> {
  final Map<String, TextEditingController> _controllers = {
    for (final f in _fields) f.$1: TextEditingController(),
  };
  // Evidence photos already on the NC (the last responseHistory cycle's
  // photos — non-empty only on a resubmission after a rejection) that the
  // auditee is keeping as-is, vs newly picked File[] for this submission.
  final List<String> _existingPhotos = [];
  final List<File> _photos = [];
  bool _isSubmitting = false;

  // Set when it turned out not to be this person's turn any more while they had already
  // typed: the text stays on screen, but there is nothing left to submit it to.
  bool _tooLate = false;

  // The NC as last read: what it was opened with, then the server's own copy.
  late NcModel _nc = widget.nc;

  @override
  void initState() {
    super.initState();
    _prefill();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkStillWaiting());
  }

  // Pre-fill from the last submitted attempt (most recent responseHistory
  // cycle) so a resubmission after rejection edits what was already
  // written instead of retyping from a blank form — mirrors the web
  // app's Auditee.jsx RespondModal. Empty responseHistory (this NC has
  // never been responded to yet) leaves everything blank, unchanged.
  void _prefill() {
    final answers = _lastAnswers(_nc);
    for (final f in _fields) {
      _controllers[f.$1]!.text = answers[f.$1]!;
    }
    _existingPhotos
      ..clear()
      ..addAll(_lastPhotos(_nc));
  }

  static Map<String, String> _lastAnswers(NcModel nc) {
    final last = nc.responseHistory.lastOrNull;
    return {
      'correctionAction': last?.correctionAction ?? '',
      'rootCause': last?.rootCause ?? '',
      'correctiveAction': last?.correctiveAction ?? '',
      'preventiveAction': last?.preventiveAction ?? '',
    };
  }

  static List<String> _lastPhotos(NcModel nc) => nc.responseHistory.lastOrNull?.photos ?? const [];

  /// Whether the form still holds only what [_prefill] put there.
  bool get _untouched {
    final answers = _lastAnswers(_nc);
    return _photos.isEmpty &&
        listEquals(_existingPhotos, _lastPhotos(_nc)) &&
        _fields.every((f) => _controllers[f.$1]!.text == answers[f.$1]);
  }

  /// The list this was opened from may be older than the NC: one answered meanwhile (on the
  /// web, on another phone) or given to somebody else shows its thread instead of asking for
  /// the response again. Anything typed by then is kept on screen.
  Future<void> _checkStillWaiting() async {
    if (!mounted) return;
    final fresh = await context.read<NcProvider>().fetchById(widget.nc.id);
    if (!mounted || fresh == null || _isSubmitting) return;
    final untouched = _untouched;
    if (!fresh.awaitsResponseFrom(context.read<AuthProvider>().user?.id)) {
      // Not over a photo or a dialog that is open on top of the form.
      if (untouched && (ModalRoute.of(context)?.isCurrent ?? false)) {
        _showThread(fresh);
      } else {
        setState(() {
          _nc = fresh;
          _tooLate = true;
        });
      }
      return;
    }
    setState(() {
      _nc = fresh;
      if (untouched) _prefill();
    });
  }

  void _showThread(NcModel nc) => Navigator.of(context).pushReplacement(
    MaterialPageRoute<void>(builder: (_) => NcReviewScreen(nc: nc)),
  );

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  int get _totalPhotoCount => _existingPhotos.length + _photos.length;

  Future<void> _pickPhotos() async {
    final picked = await pickEvidencePhotos(context);
    if (picked.isEmpty || !mounted) return;
    final remaining = 5 - _totalPhotoCount;
    if (remaining <= 0) return;
    setState(() => _photos.addAll(picked.take(remaining)));
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    final missing = _fields.where((f) => _controllers[f.$1]!.text.trim().isEmpty).toList();
    if (missing.isNotEmpty) {
      showErrorSnackBar(context, 'All four fields are required.');
      return;
    }
    setState(() => _isSubmitting = true);
    final ncProvider = context.read<NcProvider>();
    final dashboardProvider = context.read<DashboardProvider>();
    final error = await ncProvider.respond(
          ncId: widget.nc.id,
          correctionAction: _controllers['correctionAction']!.text.trim(),
          rootCause: _controllers['rootCause']!.text.trim(),
          correctiveAction: _controllers['correctiveAction']!.text.trim(),
          preventiveAction: _controllers['preventiveAction']!.text.trim(),
          photos: _photos,
          keepPhotoUrls: _existingPhotos,
        );
    if (!mounted) return;
    if (error != null) {
      setState(() => _isSubmitting = false);
      showErrorSnackBar(context, error);
      return;
    }
    // Stays "submitting" through the refresh below and the pop: releasing the
    // button here would let a second tap resubmit an already-answered NC.
    // respond() only refreshes activeNc — the socket-driven refetch in
    // NcProvider only fires for the OTHER party's notification (the
    // auditor who raised this NC), never the auditee acting here, so
    // raisedAgainstMe and the dashboard's NC tallies need an explicit
    // refresh to show "Response Submitted" right away (same pattern as
    // nc_review_screen.dart's _handle; the loaded pages are re-read in place).
    try {
      await Future.wait([
        ncProvider.refreshAgainstMe(),
        ncProvider.fetchById(widget.nc.id), // the location list holds it too
        dashboardProvider.refreshAll(),
      ]);
    } catch (_) {
      // The response itself is saved; a failed refresh must not leave the
      // button stuck on "submitting" — the lists refresh on their next load.
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    showSuccessSnackBar(context, 'Response submitted!');
  }

  Future<void> _confirmLeaveWhileSubmitting(BuildContext context) async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Still submitting'),
        content: const Text('Your response is still being submitted. Leaving now may lose it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Wait')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Leave anyway')),
        ],
      ),
    );
    if (leave == true && context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_isSubmitting,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _confirmLeaveWhileSubmitting(context);
      },
      child: Scaffold(
      appBar: AppBar(title: Text('Respond — ${_nc.ncId}')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          NcStatusBanner(nc: _nc),
          NcDetailsHeader(nc: _nc),
          if (_nc.reopenCount > 0 && (_nc.verificationNote ?? '').isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: AppColors.red.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_outlined, size: 18, color: AppColors.readable(context, AppColors.red)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Your previous response was rejected', style: TextStyle(color: AppColors.readable(context, AppColors.red), fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(_nc.verificationNote!, style: TextStyle(color: AppColors.readable(context, AppColors.red))),
                        const SizedBox(height: 2),
                        Text(
                          "Your last answers are pre-filled below — edit what's needed and resubmit.",
                          style: TextStyle(color: AppColors.readable(context, AppColors.red), fontWeight: FontWeight.w400),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          for (final f in _fields) ...[
            Text.rich(TextSpan(children: [
              TextSpan(text: f.$2, style: const TextStyle(fontWeight: FontWeight.w600)),
              TextSpan(text: ' *', style: TextStyle(color: AppColors.red)),
            ])),
            const SizedBox(height: 2),
            Text(f.$3, style: TextStyle(color: scheme.outline, fontSize: 12)),
            const SizedBox(height: 6),
            TextField(
              controller: _controllers[f.$1],
              minLines: 3,
              maxLines: 8,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(),
            ),
            const SizedBox(height: 12),
          ],
          const Text('Photo evidence (optional)', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ..._existingPhotos.asMap().entries.map((e) => Stack(
                    clipBehavior: Clip.none,
                    children: [
                      GestureDetector(
                        onTap: () => openPhotoViewer(
                          context,
                          images: [
                            ..._existingPhotos.map((u) => NetworkImage(u) as ImageProvider),
                            ..._photos.map((f) => FileImage(f) as ImageProvider),
                          ],
                          initialIndex: e.key,
                        ),
                        child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(e.value, width: 64, height: 64, fit: BoxFit.cover)),
                      ),
                      // Positioned at -6 put two thirds of this 18px button outside
                      // the Stack's own bounds, where taps never reach it (a 12x12
                      // live area). Inside the corner, with a padded 34px target.
                      Positioned(
                        top: 0,
                        right: 0,
                        child: InkWell(
                          onTap: () => setState(() => _existingPhotos.removeAt(e.key)),
                          customBorder: const CircleBorder(),
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: CircleAvatar(radius: 9, backgroundColor: Colors.black87, child: Icon(Icons.close, size: 12, color: Colors.white)),
                          ),
                        ),
                      ),
                    ],
                  )),
              ..._photos.asMap().entries.map((e) => Stack(
                    clipBehavior: Clip.none,
                    children: [
                      GestureDetector(
                        onTap: () => openPhotoViewer(
                          context,
                          images: [
                            ..._existingPhotos.map((u) => NetworkImage(u) as ImageProvider),
                            ..._photos.map((f) => FileImage(f) as ImageProvider),
                          ],
                          initialIndex: _existingPhotos.length + e.key,
                        ),
                        child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.file(e.value, width: 64, height: 64, fit: BoxFit.cover)),
                      ),
                      Positioned(
                        top: 0,
                        right: 0,
                        child: InkWell(
                          onTap: () => setState(() => _photos.removeAt(e.key)),
                          customBorder: const CircleBorder(),
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: CircleAvatar(radius: 9, backgroundColor: Colors.black87, child: Icon(Icons.close, size: 12, color: Colors.white)),
                          ),
                        ),
                      ),
                    ],
                  )),
              if (_totalPhotoCount < 5)
                InkWell(
                  onTap: _pickPhotos,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(8)),
                    child: Icon(Icons.camera_alt_outlined, color: scheme.outline),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
          if (_tooLate) ...[
            const Text('This NC is no longer waiting for your response, so this cannot be submitted. '
                'Your text is still here if you want to copy it.'),
            const SizedBox(height: 10),
            FilledButton(onPressed: () => _showThread(_nc), child: const Text('See the NC')),
          ] else
          FilledButton(
            onPressed: _isSubmitting ? null : _submit,
            child: _isSubmitting
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Text('Submit Response'),
          ),
        ],
      ),
      ),
    );
  }
}
