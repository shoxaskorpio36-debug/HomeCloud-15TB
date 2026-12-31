import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/models/backup_folder_binding.dart';
import 'package:homecloud15tb/services/backup_folder_binding_store.dart';

BackupFolderBinding binding({
  String profileId = 'home-nas',
  String deviceId = 'DEV-0123456789ABCDEF0123456789ABCDEF',
  String root = 'Devices/Phone_01234567',
}) => BackupFolderBinding(
  profileId: profileId,
  deviceId: deviceId,
  deviceRootPath: root,
  photosPath: '$root/Photos',
  videosPath: '$root/Videos',
  documentsPath: '$root/Documents',
  sharedRootPath: 'Shared',
  sharedPhotosPath: 'Shared/Photos',
  sharedVideosPath: 'Shared/Videos',
  sharedDocumentsPath: 'Shared/Documents',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('round trips a device and shared folder binding', () {
    final original = binding();
    final restored = BackupFolderBinding.fromJson(original.toJson());

    expect(restored.profileId, original.profileId);
    expect(restored.deviceId, original.deviceId);
    expect(restored.photosPath, original.photosPath);
    expect(restored.sharedDocumentsPath, original.sharedDocumentsPath);
  });

  test('persists bindings independently by device and storage profile',
      () async {
    final store = BackupFolderBindingStore();
    final first = binding();
    final secondDevice = binding(
      deviceId: 'DEV-1123456789ABCDEF0123456789ABCDEF',
      root: 'Devices/Tablet_11234567',
    );
    final secondProfile = binding(
      profileId: 'second-nas',
      root: 'Devices/Phone_01234567',
    );

    await store.save(first);
    await store.save(secondDevice);
    await store.save(secondProfile);

    expect((await store.load(
      profileId: first.profileId,
      deviceId: first.deviceId,
    ))!.deviceRootPath, first.deviceRootPath);
    expect(await store.loadForProfile('home-nas'), hasLength(2));
    expect(await store.loadForProfile('second-nas'), hasLength(1));
  });

  test('serializes concurrent saves across separate store instances', () async {
    final firstStore = BackupFolderBindingStore();
    final secondStore = BackupFolderBindingStore();
    final first = binding();
    final second = binding(
      deviceId: 'DEV-1123456789ABCDEF0123456789ABCDEF',
      root: 'Devices/Tablet_11234567',
    );

    await Future.wait([
      firstStore.save(first),
      secondStore.save(second),
    ]);

    final reader = BackupFolderBindingStore();
    expect(
      (await reader.load(profileId: first.profileId, deviceId: first.deviceId))
          ?.deviceRootPath,
      first.deviceRootPath,
    );
    expect(
      (await reader.load(profileId: second.profileId, deviceId: second.deviceId))
          ?.deviceRootPath,
      second.deviceRootPath,
    );
    expect(await reader.loadForProfile('home-nas'), hasLength(2));
  });

  test('rejects category folder outside its own device directory', () {
    expect(
      () => BackupFolderBinding(
        profileId: 'home-nas',
        deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
        deviceRootPath: 'Devices/Phone',
        photosPath: 'Devices/OtherPhone/Photos',
        videosPath: 'Devices/Phone/Videos',
        documentsPath: 'Devices/Phone/Documents',
        sharedRootPath: 'Shared',
        sharedPhotosPath: 'Shared/Photos',
        sharedVideosPath: 'Shared/Videos',
        sharedDocumentsPath: 'Shared/Documents',
      ),
      throwsArgumentError,
    );
  });

  test('rejects nested category folders in device and Shared sections', () {
    expect(
      () => BackupFolderBinding(
        profileId: 'home-nas',
        deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
        deviceRootPath: 'Devices/Phone',
        photosPath: 'Devices/Phone/Media',
        videosPath: 'Devices/Phone/Media/Videos',
        documentsPath: 'Devices/Phone/Documents',
        sharedRootPath: 'Shared',
        sharedPhotosPath: 'Shared/Photos',
        sharedVideosPath: 'Shared/Videos',
        sharedDocumentsPath: 'Shared/Documents',
      ),
      throwsArgumentError,
    );

    expect(
      () => BackupFolderBinding(
        profileId: 'home-nas',
        deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
        deviceRootPath: 'Devices/Phone',
        photosPath: 'Devices/Phone/Photos',
        videosPath: 'Devices/Phone/Videos',
        documentsPath: 'Devices/Phone/Documents',
        sharedRootPath: 'Shared',
        sharedPhotosPath: 'Shared/Media',
        sharedVideosPath: 'Shared/Media/Videos',
        sharedDocumentsPath: 'Shared/Documents',
      ),
      throwsArgumentError,
    );
  });

  test('rejects case-only aliases on case-insensitive remote shares', () {
    expect(
      () => BackupFolderBinding(
        profileId: 'home-nas',
        deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
        deviceRootPath: 'Devices/Phone',
        photosPath: 'Devices/Phone/Photos',
        videosPath: 'devices/phone/photos',
        documentsPath: 'Devices/Phone/Documents',
        sharedRootPath: 'Shared',
        sharedPhotosPath: 'Shared/Photos',
        sharedVideosPath: 'Shared/Videos',
        sharedDocumentsPath: 'Shared/Documents',
      ),
      throwsArgumentError,
    );

    expect(
      () => BackupFolderBinding(
        profileId: 'home-nas',
        deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
        deviceRootPath: 'Devices/Phone',
        photosPath: 'Devices/Phone/Photos',
        videosPath: 'Devices/Phone/Videos',
        documentsPath: 'Devices/Phone/Documents',
        sharedRootPath: 'devices/phone/Shared',
        sharedPhotosPath: 'devices/phone/Shared/Photos',
        sharedVideosPath: 'devices/phone/Shared/Videos',
        sharedDocumentsPath: 'devices/phone/Shared/Documents',
      ),
      throwsArgumentError,
    );
  });

  test('rejects overlap between device and Shared areas', () {
    expect(
      () => binding(root: 'Shared/Devices/Phone'),
      throwsArgumentError,
    );
  });

  test('rejects traversal and duplicate category paths', () {
    expect(
      () => BackupFolderBinding(
        profileId: 'home-nas',
        deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
        deviceRootPath: 'Devices/Phone',
        photosPath: 'Devices/Phone/../Shared/Photos',
        videosPath: 'Devices/Phone/Videos',
        documentsPath: 'Devices/Phone/Documents',
        sharedRootPath: 'Shared',
        sharedPhotosPath: 'Shared/Photos',
        sharedVideosPath: 'Shared/Videos',
        sharedDocumentsPath: 'Shared/Documents',
      ),
      throwsArgumentError,
    );
    expect(
      () => BackupFolderBinding(
        profileId: 'home-nas',
        deviceId: 'DEV-0123456789ABCDEF0123456789ABCDEF',
        deviceRootPath: 'Devices/Phone',
        photosPath: 'Devices/Phone/Media',
        videosPath: 'Devices/Phone/Media',
        documentsPath: 'Devices/Phone/Documents',
        sharedRootPath: 'Shared',
        sharedPhotosPath: 'Shared/Photos',
        sharedVideosPath: 'Shared/Videos',
        sharedDocumentsPath: 'Shared/Documents',
      ),
      throwsArgumentError,
    );
  });

  test('fails closed if stored binding JSON is corrupt', () async {
    SharedPreferences.setMockInitialValues({
      'home_cloud_backup_folder_bindings_v1': '{broken',
    });
    await expectLater(
      BackupFolderBindingStore().loadForProfile('home-nas'),
      throwsA(isA<StateError>()),
    );
  });
}
