import 'dart:async';

import 'package:bonsoir/bonsoir.dart';

import '../main.dart' show StorageProtocol;

/// A resolved DNS-SD service. Discovery is only a hint: the advertised
/// service type and port must still be verified before a file operation.
class MdnsDiscoveredService {
  final String name;
  final String type;
  final String host;
  final int port;

  const MdnsDiscoveredService({
    required this.name,
    required this.type,
    required this.host,
    required this.port,
  });

  /// Suggests a protocol only when the DNS-SD type maps unambiguously.
  /// HTTP(S) is intentionally left undecided: it does not prove WebDAV.
  StorageProtocol? get suggestedProtocol => switch (type.toLowerCase()) {
    '_smb._tcp' => StorageProtocol.smb,
    '_ssh._tcp' => StorageProtocol.sftp,
    '_ftp._tcp' => StorageProtocol.ftp,
    _ => null,
  };

  String get description {
    switch (type.toLowerCase()) {
      case '_smb._tcp':
        return 'SMB candidate';
      case '_ssh._tcp':
        return 'SSH / SFTP candidate';
      case '_ftp._tcp':
        return 'FTP candidate';
      case '_http._tcp':
        return 'HTTP service (WebDAV not confirmed)';
      case '_https._tcp':
        return 'HTTPS service (WebDAV not confirmed)';
      default:
        return type;
    }
  }

  static MdnsDiscoveredService? fromResolvedFields({
    required String name,
    required String type,
    required int port,
    required Iterable<String> hostAddresses,
    String? hostname,
  }) {
    // Prefer resolved numeric addresses. A .local hostname is not guaranteed
    // to be resolvable by ordinary sockets on every supported platform.
    final addresses = hostAddresses
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .where((value) => !value.toLowerCase().startsWith('fe80:'))
        .toList();
    final host = addresses.isNotEmpty
        ? addresses.first
        : (hostname?.trim().isNotEmpty == true ? hostname!.trim() : '');
    if (host.isEmpty || port < 1 || port > 65535 || type.trim().isEmpty) {
      return null;
    }
    return MdnsDiscoveredService(
      name: name.trim().isEmpty ? 'Network service' : name.trim(),
      type: type.trim().toLowerCase(),
      host: host,
      port: port,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MdnsDiscoveredService &&
      name == other.name &&
      type == other.type &&
      host == other.host &&
      port == other.port;

  @override
  int get hashCode => Object.hash(name, type, host, port);
}

class MdnsDiscovery {
  static const serviceTypes = <String>[
    '_smb._tcp',
    '_ssh._tcp',
    '_ftp._tcp',
    '_http._tcp',
    '_https._tcp',
  ];

  Future<List<MdnsDiscoveredService>> discover({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final results = await Future.wait(
      serviceTypes.map((type) => _discoverType(type, timeout)),
    );
    final services = results.expand((items) => items).toSet().toList()
      ..sort((a, b) {
        final hostOrder = a.host.compareTo(b.host);
        if (hostOrder != 0) return hostOrder;
        final typeOrder = a.type.compareTo(b.type);
        if (typeOrder != 0) return typeOrder;
        return a.port.compareTo(b.port);
      });
    return services;
  }

  Future<List<MdnsDiscoveredService>> _discoverType(
    String type,
    Duration timeout,
  ) async {
    BonsoirDiscovery? discovery;
    StreamSubscription<dynamic>? subscription;
    final found = <MdnsDiscoveredService>{};
    var started = false;

    try {
      discovery = BonsoirDiscovery(type: type);
      await discovery.initialize();
      final events = discovery.eventStream;
      if (events == null) return const [];

      subscription = events.listen((event) {
        if (event is BonsoirDiscoveryServiceFoundEvent) {
          event.service.resolve(discovery!.serviceResolver);
        } else if (event is BonsoirDiscoveryServiceResolvedEvent ||
            event is BonsoirDiscoveryServiceUpdatedEvent) {
          final service = event.service;
          if (service == null) return;
          final resolved = MdnsDiscoveredService.fromResolvedFields(
            name: service.name,
            type: service.type,
            port: service.port,
            hostAddresses: service.hostAddresses,
            hostname: service.hostname,
          );
          if (resolved != null) found.add(resolved);
        }
      });

      await discovery.start();
      started = true;
      await Future<void>.delayed(timeout);
      return found.toList();
    } catch (_) {
      // One unsupported or unavailable DNS-SD service type must not prevent
      // discovery of the remaining protocols.
      return found.toList();
    } finally {
      if (started) {
        try {
          await discovery?.stop();
        } catch (_) {
          // Always release the event subscription even if native stop fails.
        }
      }
      await subscription?.cancel();
    }
  }
}
