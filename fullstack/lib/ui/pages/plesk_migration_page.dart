import 'package:flint_dart/ui.dart';

import '../components/dashboard_page_topbar.dart';

class PleskMigrationPage extends StatefulComponent {
  PleskMigrationPage({required this.plans});

  final ResourceController<List<FlintModelRecord>> plans;

  final TextEditingController hostController = TextEditingController();
  final TextEditingController apiKeyController = TextEditingController();
  final TextEditingController usernameController = TextEditingController();
  final TextEditingController passwordController = TextEditingController();
  final TextEditingController sshHostController = TextEditingController();
  final TextEditingController sshUserController =
      TextEditingController(text: 'root');
  final TextEditingController sshPortController =
      TextEditingController(text: '22');
  final TextEditingController sshKeyPathController = TextEditingController();

  String selectedPlanId = '';
  bool importDns = true;
  bool rewriteIp = true;
  bool importMailboxes = true;
  bool importFiles = false;
  bool importMaildir = false;
  bool importDatabases = false;

  bool previewing = false;
  bool importing = false;
  String statusMessage = '';
  bool isError = false;
  List<Map<String, dynamic>> previewItems = [];
  Set<String> selectedDomains = {};
  Map<String, dynamic>? importReport;

  List<FlintModelRecord> get _planList => plans.data ?? const [];

  String get _effectivePlanId {
    if (selectedPlanId.isNotEmpty) return selectedPlanId;
    if (_planList.isNotEmpty) return _planList.first.string('id') ?? '';
    return '';
  }

  Map<String, dynamic> _connectionBody() {
    return {
      'pleskHost': hostController.text.trim(),
      if (apiKeyController.text.trim().isNotEmpty)
        'pleskApiKey': apiKeyController.text.trim(),
      if (usernameController.text.trim().isNotEmpty)
        'pleskUsername': usernameController.text.trim(),
      if (passwordController.text.trim().isNotEmpty)
        'pleskPassword': passwordController.text.trim(),
      if (sshHostController.text.trim().isNotEmpty)
        'sshHost': sshHostController.text.trim(),
      'sshUser': sshUserController.text.trim().isEmpty
          ? 'root'
          : sshUserController.text.trim(),
      'sshPort': int.tryParse(sshPortController.text.trim()) ?? 22,
      if (sshKeyPathController.text.trim().isNotEmpty)
        'sshKeyPath': sshKeyPathController.text.trim(),
    };
  }

  Future<void> _preview() async {
    if (hostController.text.trim().isEmpty) {
      setState(() {
        isError = true;
        statusMessage = 'Enter your Plesk server URL or IP first.';
      });
      return;
    }

    setState(() {
      previewing = true;
      isError = false;
      statusMessage = 'Connecting to Plesk XML-RPC API...';
      previewItems = [];
      selectedDomains = {};
      importReport = null;
    });

    try {
      final res = await clientRouter.post<Map<String, dynamic>>(
        '/migrations/plesk/preview',
        body: {
          ..._connectionBody(),
          'includeCounts': true,
        },
      );
      if (res.success && res.data != null) {
        final raw = res.data!['data'];
        final items = raw is List
            ? raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
            : <Map<String, dynamic>>[];
        setState(() {
          previewing = false;
          previewItems = items;
          selectedDomains = items
              .where((item) => item['alreadyImported'] != true)
              .map((item) => item['domain'].toString())
              .toSet();
          statusMessage =
              'Found ${items.length} Plesk subscription(s). Select domains to import below.';
        });
      } else {
        setState(() {
          previewing = false;
          isError = true;
          statusMessage = res.data?['message']?.toString() ??
              'Could not connect to Plesk server.';
        });
      }
    } catch (e) {
      setState(() {
        previewing = false;
        isError = true;
        statusMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _startImport() async {
    final planId = _effectivePlanId;
    if (planId.isEmpty) {
      setState(() {
        isError = true;
        statusMessage = 'Create or select a target EuPanel plan first.';
      });
      return;
    }
    if (selectedDomains.isEmpty) {
      setState(() {
        isError = true;
        statusMessage = 'Select at least one domain to import.';
      });
      return;
    }

    setState(() {
      importing = true;
      isError = false;
      statusMessage =
          'Importing ${selectedDomains.length} domain(s) from Plesk...';
      importReport = null;
    });

    try {
      final res = await clientRouter.post<Map<String, dynamic>>(
        '/migrations/plesk/import',
        body: {
          ..._connectionBody(),
          'targetPlanId': planId,
          'domains': selectedDomains.toList(),
          'importDns': importDns,
          'rewriteIp': rewriteIp,
          'importMailboxes': importMailboxes,
          'importFiles': importFiles,
          'importMaildir': importMaildir,
          'importDatabases': importDatabases,
        },
      );
      if (res.success && res.data != null) {
        final report = res.data!['data'] is Map
            ? Map<String, dynamic>.from(res.data!['data'] as Map)
            : <String, dynamic>{};
        setState(() {
          importing = false;
          importReport = report;
          statusMessage =
              'Migration complete: ${report['succeeded'] ?? 0} succeeded, ${report['failed'] ?? 0} failed.';
        });
      } else {
        setState(() {
          importing = false;
          isError = true;
          statusMessage =
              res.data?['message']?.toString() ?? 'Plesk import failed.';
        });
      }
    } catch (e) {
      setState(() {
        importing = false;
        isError = true;
        statusMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  View build() {
    return Column(
      dartStyle: const DartStyle(gap: 20),
      children: [
        DashboardPageTopbar(
          title: 'Import from Plesk',
          subtitle:
              'Migrate subscriptions, DNS zones, mailboxes, website files, and MySQL databases from Plesk Obsidian to EuPanel.',
        ),
        if (statusMessage.isNotEmpty)
          Container(
            dartStyle: DartStyle(
              padding: const EdgeInsets.all(14),
              radius: 10,
              border: Border.all(
                color: isError ? '#ef4444' : '#0ea5e9',
              ),
              background: isError
                  ? 'rgba(239, 68, 68, 0.08)'
                  : 'rgba(14, 165, 233, 0.08)',
            ),
            child: Text.p(
              statusMessage,
              dartStyle: DartStyle(
                margin: const EdgeInsets.all(0),
                color: isError ? '#b91c1c' : '#0369a1',
                fontWeight: 600,
                fontSize: 13,
              ),
            ),
          ),
        _connectionCard(),
        if (previewItems.isNotEmpty) _previewCard(),
        if (importReport != null) _reportCard(),
      ],
    );
  }

  View _connectionCard() {
    return Container(
      dartStyle: _cardStyle,
      children: [
        Text.h3(
          '1. Source Plesk Server Connection',
          dartStyle: const DartStyle(
            margin: EdgeInsets.only(bottom: 12),
            fontSize: 16,
            fontWeight: 700,
          ),
        ),
        Grid(
          columns: '1fr',
          md: const DartStyle(gridTemplateColumns: '1fr 1fr'),
          gap: 12,
          children: [
            TextField(
              name: 'plesk-host',
              label: 'Plesk Host / URL',
              placeholder: 'https://plesk.yourdomain.com:8443',
              controller: hostController,
            ),
            TextField(
              name: 'plesk-api-key',
              label: 'Plesk API Key (optional if using username/password)',
              placeholder: 'Plesk XML-RPC API key',
              controller: apiKeyController,
            ),
            TextField(
              name: 'plesk-username',
              label: 'Plesk Admin Username',
              placeholder: 'admin',
              controller: usernameController,
            ),
            TextField(
              name: 'plesk-password',
              label: 'Plesk Admin Password',
              type: 'password',
              placeholder: '••••••••',
              controller: passwordController,
            ),
          ],
        ),
        Container(
          dartStyle: const DartStyle(
            margin: EdgeInsets.only(top: 16, bottom: 10),
          ),
          child: Text.strong(
            'Optional SSH Access (required for copying website files, Maildir & MySQL dumps)',
            dartStyle: const DartStyle(fontSize: 13, color: '#475569'),
          ),
        ),
        Grid(
          columns: '1fr',
          md: const DartStyle(gridTemplateColumns: '1fr 1fr 1fr 1fr'),
          gap: 12,
          children: [
            TextField(
              name: 'plesk-ssh-host',
              label: 'SSH Host (defaults to Plesk host)',
              placeholder: '1.2.3.4',
              controller: sshHostController,
            ),
            TextField(
              name: 'plesk-ssh-user',
              label: 'SSH User',
              controller: sshUserController,
            ),
            TextField(
              name: 'plesk-ssh-port',
              label: 'SSH Port',
              controller: sshPortController,
            ),
            TextField(
              name: 'plesk-ssh-key',
              label: 'SSH Private Key Path on this VPS',
              placeholder: '/root/.ssh/id_ed25519',
              controller: sshKeyPathController,
            ),
          ],
        ),
        Row(
          dartStyle: const DartStyle(
            margin: EdgeInsets.only(top: 16),
            gap: 12,
            alignItems: AlignItems.center,
          ),
          children: [
            Button(
              disabled: previewing || importing,
              onPressed: (previewing || importing) ? null : (_) => _preview(),
              child: Text.span(
                previewing
                    ? 'Scanning Plesk...'
                    : 'Preview Plesk Subscriptions',
              ),
            ),
          ],
        ),
      ],
    );
  }

  View _previewCard() {
    return Container(
      dartStyle: _cardStyle,
      children: [
        Text.h3(
          '2. Select Domains & Migration Options',
          dartStyle: const DartStyle(
            margin: EdgeInsets.only(bottom: 12),
            fontSize: 16,
            fontWeight: 700,
          ),
        ),
        Grid(
          columns: '1fr',
          md: const DartStyle(gridTemplateColumns: '1fr 1fr'),
          gap: 12,
          children: [
            Select(
              name: 'plesk-target-plan',
              label: 'Target EuPanel Plan',
              value: _effectivePlanId,
              options: [
                if (_planList.isEmpty)
                  const SelectOption(value: '', label: 'No plans found'),
                for (final plan in _planList)
                  SelectOption(
                    value: plan.string('id') ?? '',
                    label: plan.string('name') ?? 'Plan',
                  ),
              ],
              onChanged: (event) =>
                  setState(() => selectedPlanId = FlintEvent.value(event)),
            ),
            Column(
              dartStyle: const DartStyle(gap: 6),
              children: [
                Checkbox(
                  label: 'Import DNS records & sync to PowerDNS',
                  checked: importDns,
                  onChanged: (e) =>
                      setState(() => importDns = FlintEvent.checked(e)),
                ),
                Checkbox(
                  label: 'Rewrite old Plesk IP -> this EuPanel server IP',
                  checked: rewriteIp,
                  onChanged: (e) =>
                      setState(() => rewriteIp = FlintEvent.checked(e)),
                ),
                Checkbox(
                  label: 'Import Email Mailboxes (Postfix + Dovecot)',
                  checked: importMailboxes,
                  onChanged: (e) =>
                      setState(() => importMailboxes = FlintEvent.checked(e)),
                ),
                Checkbox(
                  label: 'Copy Website Files via SSH rsync (httpdocs)',
                  checked: importFiles,
                  onChanged: (e) =>
                      setState(() => importFiles = FlintEvent.checked(e)),
                ),
                Checkbox(
                  label: 'Copy Existing Emails via SSH rsync (Maildir)',
                  checked: importMaildir,
                  onChanged: (e) =>
                      setState(() => importMaildir = FlintEvent.checked(e)),
                ),
                Checkbox(
                  label: 'Dump & Import MySQL Databases via SSH',
                  checked: importDatabases,
                  onChanged: (e) =>
                      setState(() => importDatabases = FlintEvent.checked(e)),
                ),
              ],
            ),
          ],
        ),
        Column(
          dartStyle: const DartStyle(
            margin: EdgeInsets.only(top: 16),
            gap: 8,
          ),
          children: [
            for (final item in previewItems) _domainRow(item),
          ],
        ),
        Row(
          dartStyle: const DartStyle(
            margin: EdgeInsets.only(top: 16),
            gap: 12,
          ),
          children: [
            Button(
              disabled: importing || selectedDomains.isEmpty,
              onPressed: (importing || selectedDomains.isEmpty)
                  ? null
                  : (_) => _startImport(),
              child: Text.span(
                importing
                    ? 'Importing...'
                    : 'Import ${selectedDomains.length} Selected Domain(s)',
              ),
            ),
          ],
        ),
      ],
    );
  }

  View _domainRow(Map<String, dynamic> item) {
    final domain = item['domain'].toString();
    final checked = selectedDomains.contains(domain);
    final already = item['alreadyImported'] == true;
    final dnsCount = item['dnsRecordCount'];
    final mailCount = item['mailboxCount'];
    final details = [
      'Status: ${item['pleskStatus'] ?? 'active'}',
      if ((item['pleskIp'] ?? '').toString().isNotEmpty)
        'IP: ${item['pleskIp']}',
      if (dnsCount != null) '$dnsCount DNS',
      if (mailCount != null) '$mailCount Mailboxes',
      if (already) 'Already in EuPanel',
    ].join(' · ');

    return Container(
      dartStyle: const DartStyle(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        radius: 8,
        border: Border.all(color: '#e2e8f0'),
        display: Display.flex,
        alignItems: AlignItems.center,
        justifyContent: JustifyContent.between,
        gap: 12,
      ),
      children: [
        Checkbox(
          label: domain,
          checked: checked,
          onChanged: (e) {
            setState(() {
              if (FlintEvent.checked(e)) {
                selectedDomains.add(domain);
              } else {
                selectedDomains.remove(domain);
              }
            });
          },
        ),
        Text.small(
          details,
          dartStyle: const DartStyle(color: '#64748b', fontSize: 12),
        ),
      ],
    );
  }

  View _reportCard() {
    final results = (importReport?['results'] as List? ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();

    return Container(
      dartStyle: _cardStyle,
      children: [
        Text.h3(
          '3. Migration Report',
          dartStyle: const DartStyle(
            margin: EdgeInsets.only(bottom: 12),
            fontSize: 16,
            fontWeight: 700,
          ),
        ),
        Column(
          dartStyle: const DartStyle(gap: 10),
          children: [
            for (final r in results)
              Container(
                dartStyle: DartStyle(
                  padding: const EdgeInsets.all(12),
                  radius: 8,
                  border: Border.all(
                    color: r['status'] == 'imported' ? '#10b981' : '#ef4444',
                  ),
                ),
                child: Column(
                  dartStyle: const DartStyle(gap: 4),
                  children: [
                    Text.strong(
                      '${r['domain']} — ${r['status']}',
                      dartStyle: const DartStyle(fontSize: 14),
                    ),
                    if (r['error'] != null)
                      Text.small(
                        r['error'].toString(),
                        dartStyle: const DartStyle(color: '#b91c1c'),
                      )
                    else
                      Text.small(
                        'Subscription: ${r['subscriptionAction'] ?? 'ok'}'
                        ' · DNS imported: ${(r['dns'] is Map ? r['dns']['imported'] : 0) ?? 0}'
                        ' · Mailboxes: ${(r['mailboxes'] is Map ? r['mailboxes']['count'] : 0) ?? 0}'
                        ' · Files synced: ${(r['files'] is Map ? r['files']['synced'] : false) == true ? 'Yes' : 'No'}'
                        ' · DBs imported: ${(r['databases'] is Map ? r['databases']['imported'] : 0) ?? 0}',
                        dartStyle: const DartStyle(color: '#475569'),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}

const _cardStyle = DartStyle(
  padding: EdgeInsets.all(20),
  radius: 12,
  background: '#ffffff',
  border: Border.all(color: '#e2e8f0'),
);
