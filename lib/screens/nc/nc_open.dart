import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/nc_model.dart';
import '../../providers/auth_provider.dart';
import 'nc_response_screen.dart';
import 'nc_review_screen.dart';

/// Opens an NC on the screen that fits the signed-in person — the one rule every list,
/// report, calendar and notification goes through: the response form only when it is THEIR
/// turn to answer (the server refuses anybody else's response), else its thread. Completes
/// when that screen is left.
Future<void> openNc(BuildContext context, NcModel nc) {
  final respond = nc.awaitsResponseFrom(context.read<AuthProvider>().user?.id);
  return Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => respond ? NcResponseScreen(nc: nc) : NcReviewScreen(nc: nc)),
  );
}
