import 'dart:convert';

/// Stable identity for this installation of Home Cloud on one device.
/// The random ID, not the editable display name, is used for folder binding.
class BackupDeviceIdentity {
  final String deviceId;
  final String displayName;

  const BackupDeviceIdentity({
    required this.deviceId,
    required this.displayName,
  });

  BackupDeviceIdentity copyWith({String? displayName}) =>
      BackupDeviceIdentity(
        deviceId: deviceId,
        displayName: displayName ?? this.displayName,
      );

  Map<String, Object?> toJson() => {
        'deviceId': deviceId,
        'displayName': displayName,
      };

  factory BackupDeviceIdentity.fromJson(Map<String, Object?> json) {
    final deviceId = json['deviceId'];
    final displayName = json['displayName'];
    if (deviceId is! String ||
        !RegExp(r'^DEV-[A-F0-9]{32}$').hasMatch(deviceId) ||
        displayName is! String ||
        displayName.trim().isEmpty) {
      throw const FormatException('Некорректная идентичность устройства.');
    }
    return BackupDeviceIdentity(
      deviceId: deviceId,
      displayName: displayName.trim(),
    );
  }

  String encode() => jsonEncode(toJson());

  factory BackupDeviceIdentity.decode(String raw) =>
      BackupDeviceIdentity.fromJson(
        jsonDecode(raw) as Map<String, Object?>,
      );
}
