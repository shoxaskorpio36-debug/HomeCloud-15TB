import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// A Windows WS-Discovery endpoint (also used by some network appliances).
/// The advertised XAddr is only a candidate address; it is never treated as
/// proof that SMB or another file protocol is available.
class WsDiscoveredDevice {
  final String host;
  final Uri address;
  final String? displayName;

  const WsDiscoveredDevice({
    required this.host,
    required this.address,
    this.displayName,
  });

  @override
  bool operator ==(Object other) =>
      other is WsDiscoveredDevice &&
      host == other.host &&
      address == other.address;

  @override
  int get hashCode => Object.hash(host, address);
}

class WsDiscovery {
  static const multicastAddress = '239.255.255.250';
  static const multicastPort = 3702;

  static WsDiscoveredDevice? parseResponse(String xml) {
    // WS-Discovery responses use namespace prefixes that vary by device.
    // Match the local element name rather than assuming a specific prefix.
    final xaddrsMatch = RegExp(
      r'<(?:[A-Za-z0-9_]+:)?XAddrs\b[^>]*>(.*?)</(?:[A-Za-z0-9_]+:)?XAddrs\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(xml);
    if (xaddrsMatch == null) return null;

    final candidates = xaddrsMatch.group(1)!.trim().split(RegExp(r'\s+'));
    Uri? address;
    for (final candidate in candidates) {
      final parsed = Uri.tryParse(candidate);
      if (parsed != null &&
          parsed.hasAuthority &&
          parsed.host.isNotEmpty &&
          (parsed.scheme == 'http' || parsed.scheme == 'https')) {
        address = parsed;
        break;
      }
    }
    if (address == null) return null;

    String? name;
    final scopesMatch = RegExp(
      r'<(?:[A-Za-z0-9_]+:)?Scopes\b[^>]*>(.*?)</(?:[A-Za-z0-9_]+:)?Scopes\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(xml);
    if (scopesMatch != null) {
      final scope = RegExp(r'(?:^|\s)dn:([^\s]+)', caseSensitive: false)
          .firstMatch(scopesMatch.group(1)!.trim());
      if (scope != null) {
        final raw = scope.group(1)!;
        try {
          name = Uri.decodeComponent(raw.replaceAll('+', ' '));
        } on FormatException {
          name = raw;
        }
      }
    }

    return WsDiscoveredDevice(
      host: address.host,
      address: address,
      displayName: name?.trim().isEmpty == true ? null : name?.trim(),
    );
  }

  Future<List<WsDiscoveredDevice>> discover({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? subscription;
    Timer? timer;
    final devices = <WsDiscoveredDevice>{};
    final done = Completer<void>();

    try {
      final bound = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      ).timeout(const Duration(seconds: 3));
      socket = bound;

      final random = Random.secure();
      final id = List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
      final messageId = 'urn:uuid:${id.substring(0, 8)}-${id.substring(8, 12)}-4${id.substring(13, 16)}-${(8 + random.nextInt(4)).toRadixString(16)}${id.substring(17, 20)}-${id.substring(20, 32)}';
      final probe = '''<?xml version="1.0" encoding="UTF-8"?>
<e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope"
 xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing"
 xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery"
 >
 <e:Header>
  <w:MessageID>$messageId</w:MessageID>
  <w:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>
  <w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action>
 </e:Header>
 <e:Body><d:Probe/></e:Body>
</e:Envelope>''';

      subscription = bound.listen((event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = bound.receive()) != null) {
          final xml = utf8.decode(datagram!.data, allowMalformed: true);
          final device = parseResponse(xml);
          if (device != null) devices.add(device);
        }
      });

      bound.send(
        utf8.encode(probe),
        InternetAddress(multicastAddress),
        multicastPort,
      );
      timer = Timer(timeout, () {
        if (!done.isCompleted) done.complete();
      });
      await done.future;
      return devices.toList()
        ..sort((a, b) => a.host.compareTo(b.host));
    } finally {
      timer?.cancel();
      await subscription?.cancel();
      socket?.close();
    }
  }
}
