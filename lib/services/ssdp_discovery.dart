import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Small, permission-light SSDP discovery client.
///
/// It discovers UPnP/SSDP advertisements (often routers and some NAS devices).
/// It does not assume that an advertised device exposes SMB, WebDAV or files.
class SsdpDiscoveredDevice {
  final String host;
  final Uri location;
  final String? server;
  final String? serviceType;
  final String? uniqueServiceName;

  const SsdpDiscoveredDevice({
    required this.host,
    required this.location,
    this.server,
    this.serviceType,
    this.uniqueServiceName,
  });

  String get displayName => server?.trim().isNotEmpty == true
      ? server!.trim()
      : 'UPnP-устройство';

  @override
  bool operator ==(Object other) =>
      other is SsdpDiscoveredDevice &&
      host == other.host &&
      location == other.location;

  @override
  int get hashCode => Object.hash(host, location);
}

class SsdpDiscovery {
  static const multicastAddress = '239.255.255.250';
  static const multicastPort = 1900;

  static SsdpDiscoveredDevice? parseResponse(String response) {
    final lines = response.split(RegExp(r'\r?\n'));
    if (lines.isEmpty ||
        !lines.first.trim().toUpperCase().startsWith('HTTP/1.1 200')) {
      return null;
    }

    final headers = <String, String>{};
    for (final line in lines.skip(1)) {
      final separator = line.indexOf(':');
      if (separator <= 0) continue;
      final key = line.substring(0, separator).trim().toLowerCase();
      final value = line.substring(separator + 1).trim();
      if (key.isNotEmpty && value.isNotEmpty) headers[key] = value;
    }

    final rawLocation = headers['location'];
    if (rawLocation == null) return null;
    final location = Uri.tryParse(rawLocation);
    if (location == null ||
        !location.hasAuthority ||
        location.host.isEmpty ||
        (location.scheme != 'http' && location.scheme != 'https')) {
      return null;
    }

    return SsdpDiscoveredDevice(
      host: location.host,
      location: location,
      server: headers['server'],
      serviceType: headers['st'],
      uniqueServiceName: headers['usn'],
    );
  }

  Future<List<SsdpDiscoveredDevice>> discover({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    RawDatagramSocket? socket;
    final devices = <SsdpDiscoveredDevice>{};
    final done = Completer<void>();
    Timer? timer;
    StreamSubscription<RawSocketEvent>? subscription;

    try {
      final boundSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      ).timeout(const Duration(seconds: 3));
      socket = boundSocket;
      const request = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: ssdp:all\r\n\r\n';

      subscription = boundSocket.listen((event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = socket!.receive()) != null) {
          final response = utf8.decode(datagram!.data, allowMalformed: true);
          final device = parseResponse(response);
          if (device != null) devices.add(device);
        }
      });

      boundSocket.send(
        utf8.encode(request),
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
