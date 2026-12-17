import 'package:backend/services/plesk_import_service.dart';
import 'package:flint_dart/flint_dart.dart';

class PleskImportController extends Controller {
  final PleskImportService _importer = PleskImportService();

  bool _isAdmin(Map<String, dynamic>? user) {
    return user?['role']?.toString().toLowerCase() == 'admin';
  }

  PleskConnectionConfig _configFromBody(Map<String, dynamic> body) {
    return PleskConnectionConfig(
      host: (body['pleskHost'] ?? body['host'] ?? '').toString().trim(),
      username: body['pleskUsername']?.toString() ?? body['username']?.toString(),
      password: body['pleskPassword']?.toString() ?? body['password']?.toString(),
      apiKey: body['pleskApiKey']?.toString() ?? body['apiKey']?.toString(),
      sshHost: body['sshHost']?.toString(),
      sshPort: int.tryParse((body['sshPort'] ?? '22').toString()) ?? 22,
      sshUser: (body['sshUser'] ?? 'root').toString().trim(),
      sshKeyPath: body['sshKeyPath']?.toString(),
    );
  }

  /// POST /migrations/plesk/preview
  Future<Response> preview() async {
    try {
      final user = await req.user;
      if (!_isAdmin(user)) {
        return res.status(403).json({
          'status': 'error',
          'message': 'Admin access required for Plesk migration.',
        });
      }

      final body = await req.json();
      final config = _configFromBody(body);
      if (config.host.isEmpty) {
        return res.status(422).json({
          'status': 'error',
          'message': 'pleskHost is required.',
        });
      }

      final includeCounts = body['includeCounts'] == true;
      final items = await _importer.previewSubscriptions(
        config,
        includeCounts: includeCounts,
      );

      return res.json({
        'status': 'success',
        'count': items.length,
        'data': items,
      });
    } catch (e) {
      return res.status(500).json({
        'status': 'error',
        'message': e.toString().replaceFirst('Exception: ', ''),
      });
    }
  }

  /// POST /migrations/plesk/import
  Future<Response> importFromPlesk() async {
    try {
      final user = await req.user;
      if (!_isAdmin(user)) {
        return res.status(403).json({
          'status': 'error',
          'message': 'Admin access required for Plesk migration.',
        });
      }

      final body = await req.json();
      final config = _configFromBody(body);
      final targetPlanId =
          (body['targetPlanId'] ?? body['planId'] ?? '').toString().trim();
      if (config.host.isEmpty || targetPlanId.isEmpty) {
        return res.status(422).json({
          'status': 'error',
          'message': 'pleskHost and targetPlanId are required.',
        });
      }

      final rawDomains = body['domains'];
      final domains = rawDomains is List
          ? rawDomains.map((e) => e.toString()).toList()
          : null;

      final report = await _importer.importDomains(
        config: config,
        createdByUserId: user!['id'].toString(),
        targetPlanId: targetPlanId,
        domains: domains,
        importDns: body['importDns'] != false,
        rewriteIp: body['rewriteIp'] != false,
        importMailboxes: body['importMailboxes'] != false,
        importFiles: body['importFiles'] == true,
        importMaildir: body['importMaildir'] == true,
        importDatabases: body['importDatabases'] == true,
      );

      return res.json({'status': 'success', 'data': report});
    } catch (e) {
      return res.status(500).json({
        'status': 'error',
        'message': e.toString().replaceFirst('Exception: ', ''),
      });
    }
  }
}
