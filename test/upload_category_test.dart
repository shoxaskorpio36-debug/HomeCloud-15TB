import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/upload_category.dart';

void main() {
  group('UploadCategoryClassifier', () {
    test('classifies common photo formats', () {
      expect(UploadCategoryClassifier.classify('IMG_001.HEIC').category, UploadCategory.photos);
      expect(UploadCategoryClassifier.classify('portrait.jpeg').category, UploadCategory.photos);
    });

    test('classifies video formats', () {
      expect(UploadCategoryClassifier.classify('movie.MP4').category, UploadCategory.videos);
      expect(UploadCategoryClassifier.classify('clip.mkv').category, UploadCategory.videos);
    });

    test('classifies document formats', () {
      expect(UploadCategoryClassifier.classify('report.PDF').category, UploadCategory.documents);
      expect(UploadCategoryClassifier.classify('table.xlsx').category, UploadCategory.documents);
    });

    test('routes unknown formats to other', () {
      expect(UploadCategoryClassifier.classify('archive.zip').category, UploadCategory.other);
      expect(UploadCategoryClassifier.classify('README').category, UploadCategory.other);
    });

    test('uses only folders that already exist', () {
      const photos = UploadCategoryInfo(UploadCategory.photos, ['Фото', 'Photos']);
      expect(UploadCategoryClassifier.findExistingFolder(['Music', 'Photos'], photos), 'Photos');
      expect(UploadCategoryClassifier.findExistingFolder(['Music'], photos), isNull);
    });
  });
}
