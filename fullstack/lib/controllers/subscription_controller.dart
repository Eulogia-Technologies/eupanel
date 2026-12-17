import 'package:flint_dart/flint_dart.dart';
import 'package:backend/models/subscription_model.dart';
import 'package:backend/services/site_file_service.dart';
import 'package:backend/services/subscription_service.dart';
import 'package:backend/services/wordpress_install_service.dart';

class SubscriptionController extends Controller {
  final SubscriptionService _service = SubscriptionService();
  final WordPressInstallService _wordpress = WordPressInstallService();
  final SiteFileService _files = const SiteFileService();

  /// GET /subscriptions
  Future<Response> index() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();

      final role = user['role']?.toString().toLowerCase() ?? 'customer';
      final isAdmin = role == 'admin';
      final userId = user['id'].toString();

      final subs = isAdmin
          ? await _service.listAll()
          : await _service.listForActor(userId: userId, role: role);

      return res.json({'status': 'success', 'data': subs});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// GET /subscriptions/:id
  Future<Response> show() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();

      final id = req.params['id'];
      if (id == null) {
        return res.status(400).json(
            {'status': 'error', 'message': 'Subscription id is required.'});
      }

      final isAdmin = user['role']?.toString().toLowerCase() == 'admin';
      final userId = user['id'].toString();

      final sub = await _service.findById(id, actorId: isAdmin ? null : userId);
      if (sub == null) {
        return res
            .status(404)
            .json({'status': 'error', 'message': 'Subscription not found.'});
      }

      return res.json({'status': 'success', 'data': sub});
    } on NotFoundException catch (e) {
      return res.status(404).json({'status': 'error', 'message': e.message});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// POST /subscriptions
  Future<Response> create() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();

      final body = await req.json();
      await Validator.validate(body, {
        'plan_id': 'required|string',
        'domain': 'required|string|min:4|max:253',
      });

      final userId = user['id'].toString();
      final planId = body['plan_id'].toString();
      final serverId = body['server_id']?.toString();
      final result = await _service.create(
        createdByUserId: userId,
        planId: planId,
        domain: body['domain'].toString(),
        serverId: serverId,
        contactEmail: body['contact_email']?.toString(),
        sslEmail: body['ssl_email']?.toString(),
      );

      final subscription =
          Map<String, dynamic>.from(result['subscription'] as Map);
      final statusCode =
          subscription['provisioning_status'] == 'success' ? 201 : 202;

      return res.status(statusCode).json({
        'status': subscription['provisioning_status'] == 'success'
            ? 'success'
            : 'provisioning_failed',
        'data': result,
        if (result.containsKey('warning')) 'warning': result['warning'],
      });
    } on ValidationException catch (e) {
      return res.status(422).json({'status': 'errors', 'errors': e.errors});
    } on NotFoundException catch (e) {
      return res.status(404).json({'status': 'error', 'message': e.message});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// DELETE /subscriptions/:id
  Future<Response> cancel() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();

      final id = req.params['id'];
      if (id == null) {
        return res.status(400).json(
            {'status': 'error', 'message': 'Subscription id is required.'});
      }

      final isAdmin = user['role']?.toString().toLowerCase() == 'admin';
      final userId = user['id'].toString();

      await _service.cancel(id, actorId: isAdmin ? null : userId);

      return res.json({
        'status': 'success',
        'message': 'Subscription cancelled and deprovisioned.'
      });
    } on NotFoundException catch (e) {
      return res.status(404).json({'status': 'error', 'message': e.message});
    } on ValidationException catch (e) {
      return res.status(422).json({'status': 'errors', 'errors': e.errors});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// POST /subscriptions/:id/suspend
  Future<Response> suspend() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final id = req.params['id'];
      if (id == null || id.isEmpty) {
        return res.status(400).json(
            {'status': 'error', 'message': 'Subscription id is required.'});
      }
      final isAdmin = user['role']?.toString().toLowerCase() == 'admin';
      final data = await _service.suspend(
        id,
        actorId: isAdmin ? null : user['id'].toString(),
      );
      return res.json({'status': 'success', 'data': data});
    } on NotFoundException catch (e) {
      return res.status(404).json({'status': 'error', 'message': e.message});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// POST /subscriptions/:id/unsuspend
  Future<Response> unsuspend() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final id = req.params['id'];
      if (id == null || id.isEmpty) {
        return res.status(400).json(
            {'status': 'error', 'message': 'Subscription id is required.'});
      }
      final isAdmin = user['role']?.toString().toLowerCase() == 'admin';
      final data = await _service.unsuspend(
        id,
        actorId: isAdmin ? null : user['id'].toString(),
      );
      return res.json({'status': 'success', 'data': data});
    } on NotFoundException catch (e) {
      return res.status(404).json({'status': 'error', 'message': e.message});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// POST /subscriptions/:id/switch-plan
  Future<Response> switchPlan() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final id = req.params['id'];
      if (id == null || id.isEmpty) {
        return res.status(400).json(
            {'status': 'error', 'message': 'Subscription id is required.'});
      }
      final body = await req.json();
      final planId = (body['plan_id'] ?? body['planId'] ?? '').toString().trim();
      if (planId.isEmpty) {
        return res.status(422).json({
          'status': 'error',
          'message': 'plan_id is required.',
        });
      }
      final isAdmin = user['role']?.toString().toLowerCase() == 'admin';
      final data = await _service.switchPlan(
        id,
        planId: planId,
        actorId: isAdmin ? null : user['id'].toString(),
      );
      return res.json({'status': 'success', 'data': data});
    } on NotFoundException catch (e) {
      return res.status(404).json({'status': 'error', 'message': e.message});
    } on ValidationException catch (e) {
      return res.status(422).json({'status': 'errors', 'errors': e.errors});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// POST /subscriptions/:id/sso
  Future<Response> createSsoSession() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final id = req.params['id'];
      if (id == null || id.isEmpty) {
        return res.status(400).json(
            {'status': 'error', 'message': 'Subscription id is required.'});
      }
      final isAdmin = user['role']?.toString().toLowerCase() == 'admin';
      final data = await _service.createSsoSession(
        id,
        actorId: isAdmin ? null : user['id'].toString(),
      );
      return res.json({'status': 'success', 'data': data});
    } on NotFoundException catch (e) {
      return res.status(404).json({'status': 'error', 'message': e.message});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// POST /subscriptions/:id/wordpress/install
  Future<Response> installWordPress() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final sub = await _resolveAccessibleSubscription(user);
      if (sub == null) {
        return res.status(404).json(
            {'status': 'error', 'message': 'Subscription not found.'});
      }

      final body = await req.json();
      final domain = (sub.primaryDomain ?? '').trim();
      final sysUser = (sub.systemUsername ?? '').trim();
      final homeDir = (sub.homeDirectory ?? '/home/$sysUser').trim();
      final docRoot = '$homeDir/public_html';

      final result = await _wordpress.install(
        domain: domain,
        systemUsername: sysUser,
        docRoot: docRoot,
        siteTitle: (body['siteTitle'] ?? body['title'] ?? domain).toString(),
        adminUser: (body['adminUser'] ?? 'admin').toString(),
        adminEmail: (body['adminEmail'] ?? 'admin@$domain').toString(),
        adminPassword: body['adminPassword']?.toString(),
      );

      return res.json({'status': 'success', 'data': result});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// GET /subscriptions/:id/files
  Future<Response> listFiles() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final sub = await _resolveAccessibleSubscription(user);
      if (sub == null) {
        return res.status(404).json(
            {'status': 'error', 'message': 'Subscription not found.'});
      }
      final docRoot = _docRootFor(sub);
      final rel = (req.query['path'] ?? '').toString();
      final entries = await _files.listFiles(docRoot, relativePath: rel);
      return res.json({'status': 'success', 'data': entries});
    } catch (e) {
      return res.status(400).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// GET /subscriptions/:id/files/read?path=...
  Future<Response> readFile() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final sub = await _resolveAccessibleSubscription(user);
      if (sub == null) {
        return res.status(404).json(
            {'status': 'error', 'message': 'Subscription not found.'});
      }
      final rel = (req.query['path'] ?? '').toString();
      final data = await _files.readFile(_docRootFor(sub), rel);
      return res.json({'status': 'success', 'data': data});
    } catch (e) {
      return res.status(400).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// POST /subscriptions/:id/files/write
  Future<Response> writeFile() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final sub = await _resolveAccessibleSubscription(user);
      if (sub == null) {
        return res.status(404).json(
            {'status': 'error', 'message': 'Subscription not found.'});
      }
      final body = await req.json();
      final rel = (body['path'] ?? '').toString();
      final content = (body['content'] ?? '').toString();
      final data = await _files.writeFile(_docRootFor(sub), rel, content);
      return res.json({'status': 'success', 'data': data});
    } catch (e) {
      return res.status(400).json({'status': 'error', 'message': e.toString()});
    }
  }

  /// DELETE /subscriptions/:id/files?path=...
  Future<Response> deleteFile() async {
    try {
      final user = await req.user;
      if (user == null) return _unauthorized();
      final sub = await _resolveAccessibleSubscription(user);
      if (sub == null) {
        return res.status(404).json(
            {'status': 'error', 'message': 'Subscription not found.'});
      }
      final rel = (req.query['path'] ?? '').toString();
      final data = await _files.deleteFile(_docRootFor(sub), rel);
      return res.json({'status': 'success', 'data': data});
    } catch (e) {
      return res.status(400).json({'status': 'error', 'message': e.toString()});
    }
  }

  Future<Subscription?> _resolveAccessibleSubscription(
    Map<String, dynamic> user,
  ) async {
    final id = req.params['id'];
    if (id == null || id.isEmpty) return null;
    final sub = await Subscription().find(id);
    if (sub == null) return null;
    final isAdmin = user['role']?.toString().toLowerCase() == 'admin';
    final actorId = user['id'].toString();
    if (!isAdmin && sub.userId != actorId && sub.createdByUserId != actorId) {
      return null;
    }
    return sub;
  }

  String _docRootFor(Subscription sub) {
    final home = (sub.homeDirectory ?? '/home/${sub.systemUsername}').trim();
    return '$home/public_html';
  }

  Future<Response> _unauthorized() =>
      res.status(401).json({'status': 'error', 'message': 'Unauthorized'});
}
