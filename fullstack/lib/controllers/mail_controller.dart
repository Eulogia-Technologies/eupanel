import 'package:backend/models/mail_account_model.dart';
import 'package:backend/services/job_service.dart';
import 'package:backend/services/mail_provisioning_service.dart';
import 'package:backend/services/powerdns_service.dart';
import 'package:flint_dart/flint_dart.dart';

class MailController extends Controller {
  final MailProvisioningService _provisioning = MailProvisioningService();
  final PowerDnsService _powerDns = PowerDnsService();

  String _webmailUrlFor(String domain) {
    final clean = domain.trim().toLowerCase();
    if (clean.isNotEmpty) return 'https://webmail.$clean';
    return FlintEnv.get('WEBMAIL_BASE_URL', '').trim();
  }

  Future<Response> index() async {
    final domainFilter = (req.query['domain'] ?? '').toString().trim().toLowerCase();
    final records = domainFilter.isNotEmpty
        ? await MailAccount().whereSimple('domain', domainFilter)
        : await MailAccount().all();
    final fallbackWebmail = FlintEnv.get('WEBMAIL_BASE_URL', '').trim();
    return res.json({
      'status': 'success',
      'webmailBaseUrl': fallbackWebmail,
      'data': records.map((record) {
        final map = Map<String, dynamic>.from(record.toMap());
        map.remove('password');
        final domain = (map['domain'] ?? '').toString();
        map['webmailUrl'] = _webmailUrlFor(domain);
        if (fallbackWebmail.isNotEmpty) {
          map['fallbackWebmailUrl'] = fallbackWebmail;
        }
        return map;
      }).toList(),
    });
  }

  Future<Response> create() async {
    try {
      final body = await req.json();
      await Validator.validate(body, {
        'domain': 'required|string',
        'email': 'required|email',
        'password': 'required|string|min:8',
        'status': 'string',
        'forwardTo': 'string',
      });

      final domain = body['domain'].toString().trim().toLowerCase();
      final email = body['email'].toString().trim().toLowerCase();
      final password = body['password'].toString();
      final forwardTo = body['forwardTo']?.toString().trim();

      final provisionResult = await _provisioning.createMailbox(
        email: email,
        domain: domain,
        password: password,
        forwardTo: forwardTo,
      );

      final account = await MailAccount().create({
        'siteId': body['siteId'],
        'domain': domain,
        'email': email,
        'password': Hashing().hash(password),
        'status': body['status'] ?? 'active',
        'forwardTo': forwardTo,
      });

      final job = await JobService.enqueue(
        type: 'create_mail_account',
        targetType: 'mail_account',
        targetId: account?.getAttribute<String>('id'),
        payload: {'email': email, 'domain': domain},
      );

      final safeAccount = Map<String, dynamic>.from(account?.toMap() ?? {});
      safeAccount.remove('password');
      safeAccount['webmailUrl'] = _webmailUrlFor(domain);

      final serverIp = FlintEnv.get('SERVER_IP', '').trim();
      if (_powerDns.isConfigured && serverIp.isNotEmpty) {
        try {
          await _powerDns.syncZoneRecords(domain, [
            {'name': 'webmail', 'type': 'A', 'content': serverIp, 'ttl': 3600},
            {'name': 'mail', 'type': 'A', 'content': serverIp, 'ttl': 3600},
            {'name': '@', 'type': 'MX', 'content': 'mail.$domain', 'priority': 10, 'ttl': 3600},
          ]);
        } catch (_) {}
      }

      return res.status(201).json({
        'status': 'success',
        'data': {
          'mailAccount': safeAccount,
          'webmailUrl': safeAccount['webmailUrl'],
          'provisioning': provisionResult,
          'job': job?.toMap(),
        }
      });
    } on ValidationException catch (e) {
      return res.status(422).json({'status': 'errors', 'errors': e.errors});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  Future<Response> updatePassword() async {
    try {
      final accountId = req.params['id'];
      if (accountId == null || accountId.isEmpty) {
        return res.status(400).json({
          'status': 'error',
          'message': 'Missing mail account id',
        });
      }

      final body = await req.json();
      await Validator.validate(body, {
        'password': 'required|string|min:8',
      });

      final account = await MailAccount().find(accountId);
      if (account == null) {
        return res.status(404).json({
          'status': 'error',
          'message': 'Mail account not found',
        });
      }

      final email = (account.getAttribute<String>('email') ?? '').trim();
      final password = body['password'].toString();
      final provisionResult = await _provisioning.updateMailboxPassword(
        email: email,
        password: password,
      );

      await account.update(
        id: accountId,
        data: {'password': Hashing().hash(password)},
      );

      return res.json({
        'status': 'success',
        'message': 'Mailbox password updated',
        'data': {'email': email, 'provisioning': provisionResult},
      });
    } on ValidationException catch (e) {
      return res.status(422).json({'status': 'errors', 'errors': e.errors});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  Future<Response> delete() async {
    try {
      final accountId = req.params['id'];
      if (accountId == null) {
        return res.status(400).json({'status': 'error', 'message': 'Missing mail account id'});
      }

      final account = await MailAccount().find(accountId);
      if (account == null) {
        return res.status(404).json({'status': 'error', 'message': 'Mail account not found'});
      }

      final email = (account.getAttribute<String>('email') ?? '').trim();
      final domain = (account.getAttribute<String>('domain') ?? '').trim();
      if (email.isNotEmpty && domain.isNotEmpty) {
        await _provisioning.deleteMailbox(email: email, domain: domain);
      }

      await account.delete(accountId);
      return res.json({'status': 'success', 'message': 'Mail account deleted'});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }
}

