import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../../core/services/box_sync_service.dart';

/// Progress dialog that mirrors the Java BoxHost download UI.
///
/// Shows package name, indeterminate → determinate bar, status line, and size.
/// Returns true when the payload is ready (or nothing to sync), false on cancel/fail.
class DownloadProgressDialog {
  DownloadProgressDialog._();

  /// Runs ensureDownloaded + stageSharedLib behind a modal.
  /// Call from a launch handler before the real engine launch.
  static Future<bool> run({
    required BuildContext context,
    required BoxSyncService sync,
    required String packageName,
    required String displayName,
  }) async {
    final Map<String, BoxSyncEntry> entries = sync.entries();
    final BoxSyncEntry? entry = entries[packageName];
    if (entry == null) return true;
    if (entry.path.isEmpty || entry.sha256.isEmpty) return true;
    if (await sync.isCurrent(packageName)) {
      await sync.stageSharedLib(packageName);
      return true;
    }

    final _DownloadController ctrl = _DownloadController();
    final Completer<bool> done = Completer<bool>();

    if (!context.mounted) return false;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) {
        return PopScope(
          canPop: false,
          child: AlertDialog(
            backgroundColor: const Color(0xFF151C2A),
            contentPadding: EdgeInsets.fromLTRB(20.w, 20.h, 20.w, 12.h),
            content: AnimatedBuilder(
              animation: ctrl,
              builder: (context, child) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'DOWNLOADING',
                      style: TextStyle(
                        color: const Color(0xFF2BD97F),
                        fontSize: 14.sp,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: 4.h),
                    Text(
                      displayName,
                      style: TextStyle(
                        color: const Color(0xFFF0F4F8),
                        fontSize: 13.sp,
                      ),
                    ),
                    SizedBox(height: 2.h),
                    Text(
                      packageName,
                      style: TextStyle(
                        color: const Color(0xFF64717E),
                        fontSize: 11.sp,
                      ),
                    ),
                    SizedBox(height: 12.h),
                    LinearProgressIndicator(
                      value: ctrl.indeterminate ? null : ctrl.progress,
                      backgroundColor: const Color(0xFF1B2333),
                      color: const Color(0xFF2BD97F),
                      minHeight: 6.h,
                    ),
                    SizedBox(height: 6.h),
                    Text(
                      ctrl.status,
                      style: TextStyle(
                        color: const Color(0xFF9AA7B4),
                        fontSize: 11.sp,
                      ),
                    ),
                    if (ctrl.sizeLabel.isNotEmpty) ...<Widget>[
                      SizedBox(height: 2.h),
                      Text(
                        ctrl.sizeLabel,
                        style: TextStyle(
                          color: const Color(0xFF64717E),
                          fontSize: 11.sp,
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () {
                  ctrl.cancel();
                  Navigator.of(ctx).pop();
                  if (!done.isCompleted) done.complete(false);
                },
                child: Text(
                  'Cancel',
                  style: TextStyle(
                    color: const Color(0xFF9AA7B4),
                    fontSize: 13.sp,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );

    // Download off the UI isolate.
    unawaited(() async {
      try {
        await sync.ensureDownloaded(
          packageName,
          onProgress: (int read, int total) {
            if (ctrl.cancelled) return;
            ctrl.setProgress(read, total);
          },
          onStatus: (String msg) {
            if (ctrl.cancelled) return;
            ctrl.setStatus(msg);
          },
        );
        if (ctrl.cancelled) {
          if (!done.isCompleted) done.complete(false);
          return;
        }
        await sync.stageSharedLib(packageName);
        if (context.mounted) {
          Navigator.of(context, rootNavigator: true).pop();
        }
        if (!done.isCompleted) done.complete(true);
      } catch (e) {
        if (context.mounted) {
          Navigator.of(context, rootNavigator: true).pop();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('download failed: $e')),
          );
        }
        if (!done.isCompleted) done.complete(false);
      }
    }());

    return done.future;
  }
}

class _DownloadController extends ChangeNotifier {
  bool indeterminate = true;
  double progress = 0;
  String status = 'connecting…';
  String sizeLabel = '';
  bool cancelled = false;

  void setProgress(int read, int total) {
    if (total > 0) {
      indeterminate = false;
      progress = (read / total).clamp(0.0, 1.0);
      sizeLabel = '${_human(read)} / ${_human(total)}';
      status = 'downloading ${(read * 100 / total).floor()}%';
    } else {
      sizeLabel = '${_human(read)} downloaded';
    }
    notifyListeners();
  }

  void setStatus(String message) {
    status = message;
    if (message.startsWith('verif')) {
      indeterminate = true;
      sizeLabel = '';
    }
    notifyListeners();
  }

  void cancel() {
    cancelled = true;
    notifyListeners();
  }

  static String _human(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
