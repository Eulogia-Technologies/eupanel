import 'dart:convert';
import 'dart:io';

import 'package:backend/models/database_model.dart';
import 'package:backend/models/dns_record_model.dart';
import 'package:backend/models/dns_zone_model.dart';
import 'package:backend/models/mail_account_model.dart';
import 'package:backend/models/subscription_model.dart';
import 'package:backend/services/internal_command_service.dart';
import 'package:backend/services/mail_provisioning_service.dart';
import 'package:backend/services/mysql_provisioning_service.dart';
import 'package:backend/services/password_generator_service.dart';
import 'package:backend/services/powerdns_service.dart';
import 'package:backend/services/subscription_service.dart';
import 'package:flint_dart/flint_dart.dart';
import 'package:xml/xml.dart';

class PleskConnectionConfig {
  const PleskConnectionConfig({
    required this.host,
    this.username,
    this.password,
    this.apiKey,
    this.sshHost,
    this.sshPort = 22,
    this.sshUser = 'root',
    this.sshKeyPath,
  });

  final String host;
  final String? username;
  final String? password;
  final String? apiKey;
  final String? sshHost;
  final int sshPort;
  final String sshUser;
  final String? sshKeyPath;

  String get endpointUrl {
    final trimmed = host.trim().replaceAll(RegExp(r'/$'), '');
    if (trimmed.endsWith('/enterprise/control/agent.php')) return trimmed;
    final withScheme =
        trimmed.startsWith('http://') || trimmed.startsWith('https://')
            ? trimmed
            : 'https://$trimmed:8443';
    return '$withScheme/enterprise/control/agent.php';
  }

  String get resolvedSshHost {
    if (sshHost != null && sshHost!.trim().isNotEmpty) return sshHost!.trim();
    final uri = Uri.tryParse(endpointUrl);
    return uri?.host ?? host.trim();
  }

  bool get hasSsh => resolvedSshHost.isNotEmpty;
}

/// Imports subscriptions, websites, MySQL databases, DNS records, and email
/// mailboxes from a Plesk Obsidian server into EuPanel.
class PleskImportService {
  PleskImportService({
    SubscriptionService? subscriptions,
    PowerDnsService? powerDns,
    MailProvisioningService? mailProvisioning,
    MysqlProvisioningService? mysqlProvisioning,
    InternalCommandService commands = const InternalCommandService(),
  })  : _subscriptions = subscriptions ?? SubscriptionService(),
        _powerDns = powerDns ?? PowerDnsService(),
        _mailProvisioning = mailProvisioning ?? MailProvisioningService(),
        _mysqlProvisioning = mysqlProvisioning ?? MysqlProvisioningService(),
        _commands = commands;

  final SubscriptionService _subscriptions;
  final PowerDnsService _powerDns;
  final MailProvisioningService _mailProvisioning;
  final MysqlProvisioningService _mysqlProvisioning;
  final InternalCommandService _commands;
  final PasswordGeneratorService _passwords = PasswordGeneratorService();

  /// Lists all webspaces/subscriptions on the source Plesk server and flags
  /// which ones are already imported in EuPanel.
  Future<List<Map<String, dynamic>>> previewSubscriptions(
    PleskConnectionConfig config, {
    bool includeCounts = false,
  }) async {
    const packet = '''
<packet version="1.6.9.1">
  <webspace>
    <get>
      <filter/>
      <dataset>
        <gen_info/>
        <hosting/>
      </dataset>
    </get>
  </webspace>
</packet>
''';
    final doc = await _postXml(config, packet);
    final existingSubs = await Subscription().all();
    final existingDomains = existingSubs
        .map((s) => (s.primaryDomain ?? '').trim().toLowerCase())
        .where((d) => d.isNotEmpty)
        .toSet();

    final results = <Map<String, dynamic>>[];
    for (final resultNode in doc.findAllElements('result')) {
      final status = resultNode.getElement('status')?.innerText.trim();
      if (status != 'ok') continue;
      final pleskId = resultNode.getElement('id')?.innerText.trim() ?? '';
      final genInfo = resultNode.findAllElements('gen_info').firstOrNull;
      final domain = (genInfo?.getElement('name')?.innerText ?? '').trim().toLowerCase();
      if (domain.isEmpty) continue;

      final statusCode = (genInfo?.getElement('status')?.innerText ?? '0').trim();
      final dnsIp = (genInfo?.getElement('dns_ip_address')?.innerText ?? '').trim();
      final entry = <String, dynamic>{
        'pleskId': pleskId,
        'domain': domain,
        'pleskStatus': statusCode == '0' ? 'active' : 'suspended',
        'pleskIp': dnsIp,
        'alreadyImported': existingDomains.contains(domain),
      };

      if (includeCounts && pleskId.isNotEmpty) {
        try {
          final dns = await fetchDnsRecords(config, pleskId);
          final mails = await fetchMailboxes(config, pleskId, domain);
          entry['dnsRecordCount'] = dns.length;
          entry['mailboxCount'] = mails.length;
        } catch (_) {}
      }

      results.add(entry);
    }

    return results;
  }

  /// Imports one or more domains from Plesk into EuPanel.
  Future<Map<String, dynamic>> importDomains({
    required PleskConnectionConfig config,
    required String createdByUserId,
    required String targetPlanId,
    List<String>? domains,
    bool importDns = true,
    bool rewriteIp = true,
    bool importMailboxes = true,
    bool importFiles = false,
    bool importMaildir = false,
    bool importDatabases = false,
  }) async {
    final allPlesk = await previewSubscriptions(config);
    final filterSet = domains
        ?.map((d) => d.trim().toLowerCase())
        .where((d) => d.isNotEmpty)
        .toSet();

    final targets = (filterSet == null || filterSet.isEmpty)
        ? allPlesk
        : allPlesk
            .where((item) => filterSet.contains(item['domain'].toString()))
            .toList();

    final reports = <Map<String, dynamic>>[];
    var succeeded = 0;
    var failed = 0;

    for (final item in targets) {
      final domain = item['domain'].toString();
      final pleskId = item['pleskId'].toString();
      final pleskIp = item['pleskIp'].toString();
      final wasSuspended = item['pleskStatus'] == 'suspended';

      final report = <String, dynamic>{
        'domain': domain,
        'pleskId': pleskId,
        'warnings': <String>[],
      };

      try {
        // 1. Create or reuse EuPanel subscription
        final existing = await Subscription().whereSimple('primary_domain', domain);
        late final Map<String, dynamic> subMap;
        if (existing.isNotEmpty) {
          subMap = existing.first.toMap();
          report['subscriptionAction'] = 'reused';
        } else {
          final created = await _subscriptions.create(
            createdByUserId: createdByUserId,
            planId: targetPlanId,
            domain: domain,
          );
          subMap = Map<String, dynamic>.from(created['subscription'] as Map);
          report['subscriptionAction'] = 'created';
          report['panelCredentials'] = created['credentials'];
        }

        final subId = subMap['id'].toString();
        final sysUser = (subMap['system_username'] ?? '').toString();
        final homeDir = (subMap['home_directory'] ?? '/home/$sysUser').toString();
        final docRoot = '$homeDir/public_html';
        report['subscriptionId'] = subId;

        // 2. Import DNS records
        if (importDns && pleskId.isNotEmpty) {
          final dnsRes = await _importDnsForDomain(
            config: config,
            pleskId: pleskId,
            domain: domain,
            oldIp: pleskIp,
            rewriteIp: rewriteIp,
          );
          report['dns'] = dnsRes;
        }

        // 3. Import Mailboxes (+ optional Maildir rsync)
        if (importMailboxes && pleskId.isNotEmpty) {
          final mailRes = await _importMailboxesForDomain(
            config: config,
            pleskId: pleskId,
            domain: domain,
            syncMaildir: importMaildir,
          );
          report['mailboxes'] = mailRes;
        }

        // 4. Import Website Files via rsync over SSH
        if (importFiles && config.hasSsh && Platform.isLinux) {
          final fileRes = await _syncWebsiteFilesViaSsh(
            config: config,
            domain: domain,
            docRoot: docRoot,
            sysUser: sysUser,
          );
          report['files'] = fileRes;
        }

        // 5. Import MySQL Databases via SSH mysqldump
        if (importDatabases && config.hasSsh && Platform.isLinux) {
          final dbRes = await _importDatabasesViaSsh(
            config: config,
            domain: domain,
            sysUser: sysUser,
          );
          report['databases'] = dbRes;
        }

        // 6. Preserve suspended state from Plesk
        if (wasSuspended) {
          await _subscriptions.suspend(subId);
          report['preservedSuspended'] = true;
        }

        report['status'] = 'imported';
        succeeded++;
      } catch (e) {
        report['status'] = 'failed';
        report['error'] = e.toString();
        failed++;
      }

      reports.add(report);
    }

    return {
      'total': targets.length,
      'succeeded': succeeded,
      'failed': failed,
      'results': reports,
    };
  }

  Future<List<Map<String, dynamic>>> fetchDnsRecords(
    PleskConnectionConfig config,
    String pleskSiteId,
  ) async {
    final packet = '''
<packet version="1.6.9.1">
  <dns>
    <get_rec>
      <filter>
        <site-id>${_escapeXml(pleskSiteId)}</site-id>
      </filter>
    </get_rec>
  </dns>
</packet>
''';
    final doc = await _postXml(config, packet);
    final records = <Map<String, dynamic>>[];
    for (final result in doc.findAllElements('result')) {
      if (result.getElement('status')?.innerText.trim() != 'ok') continue;
      final data = result.getElement('data');
      if (data == null) continue;
      final type = (data.getElement('type')?.innerText ?? '').trim().toUpperCase();
      final host = (data.getElement('host')?.innerText ?? '').trim();
      final value = (data.getElement('value')?.innerText ?? '').trim();
      final opt = (data.getElement('opt')?.innerText ?? '').trim();
      if (type.isEmpty || value.isEmpty) continue;
      if (type == 'SOA' || type == 'NS') continue;
      records.add({
        'name': host.isEmpty ? '@' : host,
        'type': type,
        'content': value,
        'priority': int.tryParse(opt),
        'ttl': 3600,
      });
    }
    return records;
  }

  Future<List<Map<String, dynamic>>> fetchMailboxes(
    PleskConnectionConfig config,
    String pleskSiteId,
    String domain,
  ) async {
    final packet = '''
<packet version="1.6.9.1">
  <mail>
    <get_info>
      <filter>
        <site-id>${_escapeXml(pleskSiteId)}</site-id>
      </filter>
      <mailbox/>
    </get_info>
  </mail>
</packet>
''';
    final doc = await _postXml(config, packet);
    final mailboxes = <Map<String, dynamic>>[];
    for (final mailname in doc.findAllElements('mailname')) {
      final local = (mailname.getElement('name')?.innerText ?? '').trim().toLowerCase();
      if (local.isEmpty) continue;
      final enabled = mailname.getElement('mailbox')?.getElement('enabled')?.innerText.trim();
      if (enabled == 'false') continue;
      mailboxes.add({
        'local': local,
        'email': '$local@$domain',
        'domain': domain,
      });
    }
    return mailboxes;
  }

  Future<Map<String, dynamic>> _importDnsForDomain({
    required PleskConnectionConfig config,
    required String pleskId,
    required String domain,
    required String oldIp,
    required bool rewriteIp,
  }) async {
    final pleskRecords = await fetchDnsRecords(config, pleskId);
    final newIp = FlintEnv.get('SERVER_IP', '').trim();

    final existingZones = await DnsZone().whereSimple('domain', domain);
    final zone = existingZones.isNotEmpty
        ? existingZones.first
        : await DnsZone().create({'domain': domain, 'status': 'active'});
    final zoneId = zone?.getAttribute<String>('id') ?? '';
    if (zoneId.isEmpty) return {'imported': 0};

    await _powerDns.createZone(domain);

    var imported = 0;
    for (final rec in pleskRecords) {
      var content = rec['content'].toString();
      if (rewriteIp &&
          rec['type'] == 'A' &&
          newIp.isNotEmpty &&
          oldIp.isNotEmpty &&
          content == oldIp) {
        content = newIp;
      }
      await DnsRecord().create({
        'zoneId': zoneId,
        'name': rec['name'],
        'type': rec['type'],
        'content': content,
        'ttl': rec['ttl'] ?? 3600,
        'priority': rec['priority'],
      });
      imported++;
    }

    final allRecords = await DnsRecord().whereSimple('zoneId', zoneId);
    final pdns = await _powerDns.syncZoneRecords(
      domain,
      allRecords.map((r) => r.toMap()).toList(),
    );

    return {'imported': imported, 'zoneId': zoneId, 'powerdns': pdns};
  }

  Future<Map<String, dynamic>> _importMailboxesForDomain({
    required PleskConnectionConfig config,
    required String pleskId,
    required String domain,
    required bool syncMaildir,
  }) async {
    final pleskMailboxes = await fetchMailboxes(config, pleskId, domain);
    final existing = await MailAccount().whereSimple('domain', domain);
    final existingEmails = existing
        .map((m) => (m.getAttribute<String>('email') ?? '').trim().toLowerCase())
        .toSet();

    final createdList = <Map<String, dynamic>>[];
    for (final mb in pleskMailboxes) {
      final email = mb['email'].toString();
      final local = mb['local'].toString();
      if (existingEmails.contains(email)) {
        createdList.add({'email': email, 'action': 'skipped_existing'});
        continue;
      }
      final newPassword = _passwords.generate(length: 14);
      final prov = await _mailProvisioning.createMailbox(
        email: email,
        domain: domain,
        password: newPassword,
      );
      await MailAccount().create({
        'domain': domain,
        'email': email,
        'password': Hashing().hash(newPassword),
        'status': 'active',
      });

      bool maildirSynced = false;
      if (syncMaildir && config.hasSsh && Platform.isLinux) {
        final sshCmd = _sshOption(config);
        final res = await _commands.run(
          'rsync',
          [
            '-az',
            '-e',
            sshCmd,
            '${config.sshUser}@${config.resolvedSshHost}:/var/qmail/mailnames/$domain/$local/Maildir/',
            '/var/mail/vhosts/$domain/$local/Maildir/',
          ],
          timeout: const Duration(minutes: 5),
          throwOnError: false,
        );
        maildirSynced = res.succeeded;
        if (maildirSynced) {
          await _commands.run(
            'chown',
            ['-R', '5000:5000', '/var/mail/vhosts/$domain/$local/Maildir'],
            throwOnError: false,
          );
        }
      }

      createdList.add({
        'email': email,
        'password': newPassword,
        'action': 'created',
        'provisioned': prov['provisioned'] == true,
        'maildirSynced': maildirSynced,
      });
    }

    return {'count': createdList.length, 'items': createdList};
  }

  Future<Map<String, dynamic>> _syncWebsiteFilesViaSsh({
    required PleskConnectionConfig config,
    required String domain,
    required String docRoot,
    required String sysUser,
  }) async {
    await Directory(docRoot).create(recursive: true);
    final res = await _commands.run(
      'rsync',
      [
        '-az',
        '--delete',
        '-e',
        _sshOption(config),
        '${config.sshUser}@${config.resolvedSshHost}:/var/www/vhosts/$domain/httpdocs/',
        '$docRoot/',
      ],
      timeout: const Duration(minutes: 10),
      throwOnError: false,
    );
    if (res.succeeded && sysUser.isNotEmpty) {
      await _commands.run(
        'chown',
        ['-R', '$sysUser:$sysUser', docRoot],
        throwOnError: false,
      );
    }
    return {
      'synced': res.succeeded,
      if (!res.succeeded) 'error': res.stderr.trim(),
    };
  }

  Future<Map<String, dynamic>> _importDatabasesViaSsh({
    required PleskConnectionConfig config,
    required String domain,
    required String sysUser,
  }) async {
    // Query Plesk's PSA database for databases attached to this domain.
    final listCmd = await _commands.run(
      'ssh',
      [
        ..._sshArgs(config),
        '${config.sshUser}@${config.resolvedSshHost}',
        "plesk db -Ne \"SELECT d.name FROM data_bases d JOIN domains dom ON d.dom_id = dom.id WHERE dom.name = '$domain' AND d.type = 'mysql'\"",
      ],
      timeout: const Duration(seconds: 30),
      throwOnError: false,
    );
    if (!listCmd.succeeded) {
      return {
        'imported': 0,
        'warning': 'Could not query Plesk databases via SSH: ${listCmd.stderr.trim()}',
      };
    }

    final dbNames = listCmd.stdout
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(line))
        .toList();

    final importedDbs = <Map<String, dynamic>>[];
    for (final dbName in dbNames) {
      final dbUser = '${sysUser.isNotEmpty ? sysUser : 'eu'}_${dbName.length > 8 ? dbName.substring(0, 8) : dbName}';
      final dbPass = _passwords.generate(length: 16);
      await _mysqlProvisioning.createDatabaseAndUser(
        database: dbName,
        username: dbUser,
        password: dbPass,
      );

      final dumpRes = await _commands.run(
        'bash',
        [
          '-c',
          '${_sshOption(config)} ${config.sshUser}@${config.resolvedSshHost} '
              '"mysqldump -uadmin -p\\`cat /etc/psa/.psa.shadow\\` --single-transaction $dbName" '
              '| mysql -u root "$dbName"',
        ],
        timeout: const Duration(minutes: 10),
        throwOnError: false,
      );

      await DatabaseModel().create({
        'serverId': 'local',
        'engine': 'mysql',
        'name': dbName,
        'username': dbUser,
        'password': Hashing().hash(dbPass),
        'status': dumpRes.succeeded ? 'active' : 'import_failed',
      });

      importedDbs.add({
        'name': dbName,
        'username': dbUser,
        'password': dbPass,
        'dumped': dumpRes.succeeded,
        if (!dumpRes.succeeded) 'error': dumpRes.stderr.trim(),
      });
    }

    return {'imported': importedDbs.length, 'databases': importedDbs};
  }

  List<String> _sshArgs(PleskConnectionConfig config) {
    return [
      '-o',
      'StrictHostKeyChecking=no',
      '-o',
      'BatchMode=yes',
      '-p',
      config.sshPort.toString(),
      if (config.sshKeyPath != null && config.sshKeyPath!.trim().isNotEmpty) ...[
        '-i',
        config.sshKeyPath!.trim(),
      ],
    ];
  }

  String _sshOption(PleskConnectionConfig config) {
    final parts = ['ssh', ..._sshArgs(config)];
    return parts.join(' ');
  }

  Future<XmlDocument> _postXml(
    PleskConnectionConfig config,
    String xmlBody,
  ) async {
    final uri = Uri.parse(config.endpointUrl);
    final client = HttpClient()
      ..badCertificateCallback = (_, __, ___) => true;
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'text/xml; charset=utf-8');
      if (config.apiKey != null && config.apiKey!.trim().isNotEmpty) {
        req.headers.set('KEY', config.apiKey!.trim());
      } else {
        req.headers.set('HTTP_AUTH_LOGIN', config.username ?? '');
        req.headers.set('HTTP_AUTH_PASSWD', config.password ?? '');
      }
      req.write(xmlBody);
      final res = await req.close();
      final raw = await utf8.decoder.bind(res).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('Plesk XML-RPC error (${res.statusCode}): $raw');
      }
      return XmlDocument.parse(raw);
    } finally {
      client.close(force: true);
    }
  }

  String _escapeXml(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
