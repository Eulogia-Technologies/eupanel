import 'dart:convert';
import 'dart:io';

import 'package:flint_dart/flint_dart.dart';

/// Live PowerDNS Authoritative HTTP API client.
///
/// Reads `PDNS_API_URL` (default `http://127.0.0.1:8081/api/v1/servers/localhost`)
/// and `PDNS_API_KEY` from `.env`.
class PowerDnsService {
  PowerDnsService({
    String? apiBaseUrl,
    String? apiKey,
  })  : _apiBaseUrl = apiBaseUrl,
        _apiKey = apiKey;

  final String? _apiBaseUrl;
  final String? _apiKey;

  String get apiBaseUrl {
    final raw =
        (_apiBaseUrl ?? FlintEnv.get('PDNS_API_URL', 'http://127.0.0.1:8081'))
            .trim();
    final trimmed = raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
    if (trimmed.endsWith('/api/v1/servers/localhost')) {
      return trimmed;
    }
    if (trimmed.endsWith('/api/v1')) {
      return '$trimmed/servers/localhost';
    }
    return '$trimmed/api/v1/servers/localhost';
  }

  String get apiKey => (_apiKey ?? FlintEnv.get('PDNS_API_KEY', '')).trim();

  bool get isConfigured => apiKey.isNotEmpty;

  String _canonical(String name) {
    final clean = name.trim().toLowerCase();
    if (clean.isEmpty) return '.';
    return clean.endsWith('.') ? clean : '$clean.';
  }

  String _canonicalRecordName(String name, String zoneDomain) {
    final clean = name.trim().toLowerCase();
    final cleanZone = zoneDomain.trim().toLowerCase().replaceAll(RegExp(r'\.$'), '');
    if (clean.isEmpty || clean == '@') return _canonical(cleanZone);
    if (clean.endsWith('.')) return clean;
    if (clean == cleanZone || clean.endsWith('.$cleanZone')) {
      return '$clean.';
    }
    return '$clean.$cleanZone.';
  }

  String _formatContent(String type, String content, int? priority) {
    final t = type.trim().toUpperCase();
    final c = content.trim();
    if (t == 'TXT') {
      if (c.startsWith('"') && c.endsWith('"')) return c;
      return '"${c.replaceAll('"', r'\"')}"';
    }
    if (t == 'MX') {
      final hasPrio = RegExp(r'^\d+\s+').hasMatch(c);
      final target = hasPrio ? c : '${priority ?? 10} $c';
      return target.endsWith('.') ? target : '$target.';
    }
    if (t == 'CNAME' || t == 'NS' || t == 'PTR') {
      return c.endsWith('.') ? c : '$c.';
    }
    return c;
  }

  Future<Map<String, dynamic>> createZone(
    String domain, {
    List<String>? nameservers,
  }) async {
    if (!isConfigured) {
      return {'synced': false, 'warning': 'PDNS_API_KEY not configured'};
    }
    final canonicalZone = _canonical(domain);
    final nsList = (nameservers ??
            FlintEnv.get('PDNS_NAMESERVERS', 'ns1.$domain,ns2.$domain')
                .split(','))
        .map((n) => _canonical(n))
        .where((n) => n != '.')
        .toList();

    final res = await _request(
      'POST',
      '/zones',
      body: {
        'name': canonicalZone,
        'kind': 'Native',
        'nameservers': nsList,
      },
    );
    return {
      'synced': res['statusCode'] == 201 || res['statusCode'] == 409,
      'statusCode': res['statusCode'],
      'data': res['data'],
    };
  }

  Future<Map<String, dynamic>> syncZoneRecords(
    String domain,
    List<Map<String, dynamic>> records,
  ) async {
    if (!isConfigured) {
      return {'synced': false, 'warning': 'PDNS_API_KEY not configured'};
    }
    final canonicalZone = _canonical(domain);
    final grouped = <String, List<Map<String, dynamic>>>{};

    for (final rec in records) {
      final type = (rec['type'] ?? '').toString().trim().toUpperCase();
      final content = (rec['content'] ?? '').toString().trim();
      if (type.isEmpty || content.isEmpty) continue;
      final name = _canonicalRecordName(
        (rec['name'] ?? '@').toString(),
        domain,
      );
      final key = '$name|$type';
      grouped.putIfAbsent(key, () => []).add(rec);
    }

    final rrsets = <Map<String, dynamic>>[];
    grouped.forEach((key, items) {
      final parts = key.split('|');
      final ttl = items.first['ttl'] is num
          ? (items.first['ttl'] as num).toInt()
          : int.tryParse((items.first['ttl'] ?? '').toString()) ?? 3600;
      rrsets.add({
        'name': parts[0],
        'type': parts[1],
        'ttl': ttl > 0 ? ttl : 3600,
        'changetype': 'REPLACE',
        'records': items.map((item) {
          final prio = item['priority'] is num
              ? (item['priority'] as num).toInt()
              : int.tryParse((item['priority'] ?? '').toString());
          return {
            'content': _formatContent(
              parts[1],
              (item['content'] ?? '').toString(),
              prio,
            ),
            'disabled': false,
          };
        }).toList(),
      });
    });

    if (rrsets.isEmpty) {
      return {'synced': true, 'rrsets': 0};
    }

    final res = await _request(
      'PATCH',
      '/zones/${Uri.encodeComponent(canonicalZone)}',
      body: {'rrsets': rrsets},
    );
    return {
      'synced': (res['statusCode'] as int) >= 200 && (res['statusCode'] as int) < 300,
      'statusCode': res['statusCode'],
      'rrsets': rrsets.length,
    };
  }

  Future<Map<String, dynamic>> deleteRecordSet({
    required String domain,
    required String name,
    required String type,
  }) async {
    if (!isConfigured) {
      return {'synced': false, 'warning': 'PDNS_API_KEY not configured'};
    }
    final canonicalZone = _canonical(domain);
    final res = await _request(
      'PATCH',
      '/zones/${Uri.encodeComponent(canonicalZone)}',
      body: {
        'rrsets': [
          {
            'name': _canonicalRecordName(name, domain),
            'type': type.trim().toUpperCase(),
            'changetype': 'DELETE',
          },
        ],
      },
    );
    return {
      'synced': (res['statusCode'] as int) >= 200 && (res['statusCode'] as int) < 300,
      'statusCode': res['statusCode'],
    };
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$apiBaseUrl$path');
    final client = HttpClient();
    try {
      final req = await client.openUrl(method, uri);
      req.headers.set('X-API-Key', apiKey);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      if (body != null) {
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final raw = await utf8.decoder.bind(res).join();
      dynamic decoded;
      if (raw.isNotEmpty) {
        try {
          decoded = jsonDecode(raw);
        } catch (_) {
          decoded = raw;
        }
      }
      return {'statusCode': res.statusCode, 'data': decoded};
    } finally {
      client.close(force: true);
    }
  }
}
