import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Remote package manifest + SHA-256 verified download.
///
/// Port of the Java `BoxSync` used by the Vexture injector UI.
/// Manifest lives at [manifestUrl] (GitHub raw by default).
/// Downloads land under files/boxdl and are never executed by this class.
class BoxSyncService {
  BoxSyncService({
    this.repo = 'BlurrModz/Online-lib-vexture',
    this.manifestPath = 'main/packages.json',
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String repo;
  final String manifestPath;
  final http.Client _client;

  static const Duration fetchInterval = Duration(minutes: 5);
  static const Duration connectTimeout = Duration(seconds: 10);
  static const Duration readTimeout = Duration(seconds: 20);

  String get manifestUrl =>
      'https://raw.githubusercontent.com/$repo/$manifestPath';

  String get rawBase => 'https://raw.githubusercontent.com/$repo/';

  Map<String, BoxSyncEntry>? _cached;
  DateTime? _lastFetch;
  File? _cacheFile;

  /// Package names currently known (cache only — no network).
  List<String> get packages =>
      _cached == null ? const [] : _cached!.keys.toList(growable: false);

  /// Manifest entries keyed by package (cache/disk only).
  Map<String, BoxSyncEntry> entries() =>
      Map<String, BoxSyncEntry>.unmodifiable(_cached ?? const {});

  /// True when the local file exists and matches the manifest sha256.
  /// Package-only entries (no path/sha256) count as "nothing to sync".
  Future<bool> isCurrent(String packageName) async {
    final BoxSyncEntry? entry = _cached?[packageName];
    if (entry == null) return false;
    if (entry.path.isEmpty || entry.sha256.isEmpty) return true;
    final File f = await _localFile(packageName, entry.path);
    if (!f.existsSync()) return false;
    try {
      final String hash = await _sha256(f);
      return hash.toLowerCase() == entry.sha256.toLowerCase();
    } catch (_) {
      return false;
    }
  }

  /// Force the next [refreshManifest] to hit the network.
  void invalidateCache() {
    _lastFetch = null;
  }

  /// Fetches the manifest. Blocking network — call off the UI isolate.
  /// Returns the fresh map, or null if the fetch failed (cache kept).
  Future<Map<String, BoxSyncEntry>?> refreshManifest() async {
    final DateTime now = DateTime.now();
    if (_cached != null &&
        _lastFetch != null &&
        now.difference(_lastFetch!) < fetchInterval) {
      return _cached;
    }
    try {
      final http.Response res = await _client
          .get(
            Uri.parse(manifestUrl),
            headers: const <String, String>{
              'User-Agent': 'duplika-box-sync',
              'Cache-Control': 'no-cache, no-store, must-revalidate',
              'Pragma': 'no-cache',
            },
          )
          .timeout(connectTimeout + readTimeout);
      if (res.statusCode != 200) {
        throw BoxSyncException('HTTP ${res.statusCode} for $manifestUrl');
      }
      final Map<String, BoxSyncEntry> parsed = _parseManifest(res.body);
      await _saveManifestCache(res.body);
      _cached = parsed;
      _lastFetch = DateTime.now();
      debugPrint('box_sync: manifest refreshed ${parsed.length} packages');
      return parsed;
    } catch (e, st) {
      debugPrint('box_sync: manifest fetch failed — keeping cache: $e\n$st');
      if (_cached == null) {
        try {
          _cached = await _loadManifestCache();
        } catch (_) {
          _cached = <String, BoxSyncEntry>{};
        }
      }
      return null;
    }
  }

  /// Ensures the package payload is on disk and matches sha256.
  /// Calls [onProgress] / [onStatus] on the calling isolate.
  /// Returns the local file, or null for package-only entries.
  Future<File?> ensureDownloaded(
    String packageName, {
    void Function(int bytesRead, int totalBytes)? onProgress,
    void Function(String message)? onStatus,
  }) async {
    BoxSyncEntry? entry = _cached?[packageName];
    if (entry == null) {
      await refreshManifest();
      entry = _cached?[packageName];
    }
    if (entry == null) {
      throw BoxSyncException('no manifest entry for $packageName');
    }
    if (entry.path.isEmpty || entry.sha256.isEmpty) {
      return null; // list-only entry
    }

    final File out = await _localFile(packageName, entry.path);
    final String remote =
        '$rawBase${entry.branch.isEmpty ? packageName : entry.branch}/${entry.path}';

    if (out.existsSync()) {
      try {
        final String hash = await _sha256(out);
        if (hash.toLowerCase() == entry.sha256.toLowerCase()) {
          onProgress?.call(out.lengthSync(), out.lengthSync());
          return out;
        }
      } catch (_) {
        // re-download
      }
    }

    onStatus?.call('connecting…');
    final File tmp = File('${out.path}.tmp');
    try {
      await _httpDownload(remote, tmp, onProgress: onProgress);
      onStatus?.call('verifying…');
      final String hash = await _sha256(tmp);
      if (hash.toLowerCase() != entry.sha256.toLowerCase()) {
        await tmp.delete();
        throw BoxSyncException('sha256 mismatch after download: $packageName');
      }
      if (out.existsSync()) await out.delete();
      await tmp.rename(out.path);
    } catch (e) {
      if (tmp.existsSync()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      if (e is BoxSyncException) rethrow;
      throw BoxSyncException('download failed for $packageName', e);
    }
    return out;
  }

  /// Stages the package's synced file as a shared libvexture.so under files/vexture/.
  /// Same contract as the Java stageSharedLib.
  Future<File?> stageSharedLib(String packageName) async {
    try {
      final BoxSyncEntry? entry = _cached?[packageName];
      if (entry == null) return null;
      final String file = entry.file.isNotEmpty ? entry.file : entry.path;
      if (file.isEmpty) return null;
      final File? src = await localFile(packageName);
      if (src == null || !src.existsSync()) return null;

      final Directory stageDir =
          Directory('${(await getApplicationDocumentsDirectory()).path}/vexture');
      if (!stageDir.existsSync()) {
        await stageDir.create(recursive: true);
      }
      final File dst = File('${stageDir.path}/libvexture.so');
      if (dst.existsSync() && dst.lengthSync() == src.lengthSync()) {
        debugPrint('box_sync: shared lib already staged: ${dst.path}');
        return dst;
      }
      if (dst.existsSync()) await dst.delete();
      await src.copy(dst.path);
      debugPrint('box_sync: staged shared lib: ${dst.path}');
      return dst;
    } catch (e, st) {
      debugPrint('box_sync: stageSharedLib failed for $packageName: $e\n$st');
      return null;
    }
  }

  Future<File?> localFile(String packageName) async {
    final BoxSyncEntry? entry = _cached?[packageName];
    if (entry == null || entry.path.isEmpty) return null;
    return _localFile(packageName, entry.path);
  }

  // --- internal -----------------------------------------------------------

  Future<File> _localFile(String packageName, String remotePath) async {
    final Directory dir = await _dlDir();
    return File('${dir.path}/${_fileNameFor(packageName, remotePath)}');
  }

  Future<Directory> _dlDir() async {
    final Directory root = await getApplicationDocumentsDirectory();
    final Directory dir = Directory('${root.path}/boxdl');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _manifestCacheFile() async {
    if (_cacheFile != null) return _cacheFile!;
    final Directory root = await getApplicationDocumentsDirectory();
    _cacheFile = File('${root.path}/box_manifest_cache.json');
    return _cacheFile!;
  }

  Future<void> _saveManifestCache(String body) async {
    try {
      final File f = await _manifestCacheFile();
      await f.writeAsString(body);
    } catch (e) {
      debugPrint('box_sync: manifest cache save failed: $e');
    }
  }

  Future<Map<String, BoxSyncEntry>> _loadManifestCache() async {
    final File f = await _manifestCacheFile();
    if (!f.existsSync()) return <String, BoxSyncEntry>{};
    return _parseManifest(await f.readAsString());
  }

  Map<String, BoxSyncEntry> _parseManifest(String body) {
    if (body.trim().isEmpty) {
      throw BoxSyncException('empty manifest');
    }
    final dynamic decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw BoxSyncException('manifest is not a JSON object');
    }
    final Map<String, dynamic> obj = Map<String, dynamic>.from(decoded);
    final Map<String, BoxSyncEntry> out = <String, BoxSyncEntry>{};

    final dynamic arr = obj['packages'];
    if (arr is List) {
      for (final dynamic item in arr) {
        if (item is! Map) continue;
        final Map<String, dynamic> e = Map<String, dynamic>.from(item);
        String pkg = (e['package'] as String?)?.trim() ?? '';
        if (pkg.isEmpty) pkg = (e['name'] as String?)?.trim() ?? '';
        if (pkg.isEmpty) continue;
        out[pkg] = BoxSyncEntry.fromJson(pkg, e);
      }
      return out;
    }

    for (final MapEntry<String, dynamic> kv in obj.entries) {
      final String pkg = kv.key.trim();
      if (pkg.isEmpty || kv.value is! Map) continue;
      out[pkg] =
          BoxSyncEntry.fromJson(pkg, Map<String, dynamic>.from(kv.value as Map));
    }
    return out;
  }

  Future<void> _httpDownload(
    String url,
    File dest, {
    void Function(int bytesRead, int totalBytes)? onProgress,
  }) async {
    final http.Request req = http.Request('GET', Uri.parse(url));
    req.headers['User-Agent'] = 'duplika-box-sync';
    final http.StreamedResponse res =
        await _client.send(req).timeout(connectTimeout + readTimeout);
    if (res.statusCode != 200) {
      throw BoxSyncException('HTTP ${res.statusCode} for $url');
    }
    final int total = res.contentLength ?? -1;
    int read = 0;
    final IOSink sink = dest.openWrite();
    try {
      await for (final List<int> chunk in res.stream) {
        sink.add(chunk);
        read += chunk.length;
        onProgress?.call(read, total);
      }
    } finally {
      await sink.close();
    }
  }

  Future<String> _sha256(File f) async {
    final Digest digest = await sha256.bind(f.openRead()).first;
    return digest.toString();
  }

  static String _fileNameFor(String packageName, String remotePath) {
    String base = remotePath;
    final int slash = base.lastIndexOf('/');
    if (slash >= 0) base = base.substring(slash + 1);
    return '${packageName}__$base';
  }

  void dispose() {
    _client.close();
  }
}

class BoxSyncEntry {
  const BoxSyncEntry({
    required this.packageName,
    required this.branch,
    required this.path,
    required this.sha256,
    required this.size,
    this.file = '',
  });

  final String packageName;
  final String branch;
  final String path;
  final String sha256;
  final int size;
  final String file;

  factory BoxSyncEntry.fromJson(String packageName, Map<String, dynamic> json) {
    return BoxSyncEntry(
      packageName: packageName,
      branch: (json['branch'] as String?)?.trim() ?? packageName,
      path: (json['path'] as String?)?.trim() ?? '',
      sha256: (json['sha256'] as String?)?.trim().toLowerCase() ?? '',
      size: (json['size'] as num?)?.toInt() ?? 0,
      file: (json['file'] as String?)?.trim() ?? '',
    );
  }
}

class BoxSyncException implements Exception {
  BoxSyncException(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() =>
      cause == null ? 'BoxSyncException: $message' : 'BoxSyncException: $message ($cause)';
}
