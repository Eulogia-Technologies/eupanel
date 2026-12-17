import 'dart:io';

/// Jailed file operations for EuPanel File Manager & native AI Coder API
/// (replaces `plesk-extension/eucloud-coder` natively).
class SiteFileService {
  const SiteFileService();

  String _resolveSafePath(String baseRoot, String relativePath) {
    final normalizedBase = Directory(baseRoot).absolute.path;
    final cleanRel = relativePath
        .trim()
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^/+'), '');
    if (cleanRel.contains('..')) {
      throw ArgumentError('Path traversal is not allowed.');
    }
    final target = cleanRel.isEmpty
        ? normalizedBase
        : '$normalizedBase/$cleanRel';
    final resolved = File(target).absolute.path;
    if (resolved != normalizedBase && !resolved.startsWith('$normalizedBase/')) {
      throw ArgumentError('Path escapes hosting root.');
    }
    return resolved;
  }

  Future<List<Map<String, dynamic>>> listFiles(
    String baseRoot, {
    String relativePath = '',
  }) async {
    final targetPath = _resolveSafePath(baseRoot, relativePath);
    final dir = Directory(targetPath);
    if (!await dir.exists()) return const [];

    final normalizedBase = Directory(baseRoot).absolute.path;
    final entries = <Map<String, dynamic>>[];
    await for (final entity in dir.list(followLinks: false)) {
      final stat = await entity.stat();
      final rel = entity.absolute.path.startsWith('$normalizedBase/')
          ? entity.absolute.path.substring(normalizedBase.length + 1)
          : entity.path.split('/').last;
      entries.add({
        'name': entity.path.split('/').last,
        'path': rel,
        'isDir': stat.type == FileSystemEntityType.directory,
        'size': stat.size,
        'modifiedAt': stat.modified.toIso8601String(),
      });
    }
    entries.sort((a, b) {
      final dirCmp = (b['isDir'] == true ? 1 : 0) - (a['isDir'] == true ? 1 : 0);
      if (dirCmp != 0) return dirCmp;
      return a['name'].toString().compareTo(b['name'].toString());
    });
    return entries;
  }

  Future<Map<String, dynamic>> readFile(
    String baseRoot,
    String relativePath,
  ) async {
    final targetPath = _resolveSafePath(baseRoot, relativePath);
    final file = File(targetPath);
    if (!await file.exists()) {
      throw FileSystemException('File not found', relativePath);
    }
    final content = await file.readAsString();
    return {
      'path': relativePath,
      'content': content,
      'size': content.length,
    };
  }

  Future<Map<String, dynamic>> writeFile(
    String baseRoot,
    String relativePath,
    String content,
  ) async {
    final targetPath = _resolveSafePath(baseRoot, relativePath);
    final file = File(targetPath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsString(content);
    return {
      'path': relativePath,
      'written': true,
      'size': content.length,
    };
  }

  Future<Map<String, dynamic>> deleteFile(
    String baseRoot,
    String relativePath,
  ) async {
    final targetPath = _resolveSafePath(baseRoot, relativePath);
    final file = File(targetPath);
    if (await file.exists()) {
      await file.delete();
      return {'path': relativePath, 'deleted': true};
    }
    final dir = Directory(targetPath);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
      return {'path': relativePath, 'deleted': true};
    }
    throw FileSystemException('Path not found', relativePath);
  }
}
