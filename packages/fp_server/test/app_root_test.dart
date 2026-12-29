import 'dart:io';

import 'package:fp_server/src/app_root.dart';
import 'package:test/test.dart';

void main() {
  test('new outputs stay in the app and leave existing files alone', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final app = Directory('${dir.path}/app')..createSync();
    File output(String path) => newProjectFile(app.path, path);
    expect(() => output('../outside.dart'), throwsFormatException);
    expect(() => output('${dir.path}/other.dart'), throwsFormatException);
    final saved = output('integration_test/save_test.dart')
      ..createSync(recursive: true);
    expect(() => output(saved.path), throwsFormatException);
    if (!Platform.isWindows) {
      final report = Directory('${app.path}/flutterpilot')..createSync();
      Link('${report.path}/reports').createSync(dir.path);
      expect(
        () => output('flutterpilot/reports/explore-a/report.txt'),
        throwsFormatException,
      );
      report.deleteSync(recursive: true);
      Link('${app.path}/flutterpilot').createSync(dir.path);
      expect(
        () => output('flutterpilot/flows/test.json'),
        throwsFormatException,
      );
    }
  });

  test('a POSIX path is unchanged', () {
    expect(creationLocationRoot('/Users/me/app'), '/Users/me/app');
    expect(creationLocationRoot('/Users/me/app/'), '/Users/me/app');
  });

  test('a Windows path becomes the path of its file URI', () {
    expect(creationLocationRoot(r'D:\projects\app'), '/D:/projects/app');
    expect(creationLocationRoot(r'D:\projects\app\'), '/D:/projects/app');
    expect(creationLocationRoot('C:/projects/app'), '/C:/projects/app');
  });

  test('a creation location under the root starts with it', () {
    final location = Uri.parse('file:///D:/projects/my%20app/tool/main.dart');
    expect(
      location.path.startsWith(creationLocationRoot(r'D:\projects\my app')),
      isTrue,
    );
  });
  test('a file URI path becomes a path Directory takes', () {
    expect(fileSystemPath('/D:/projects/my%20app'), 'D:/projects/my app');
    expect(fileSystemPath('/Users/me/my%20app'), '/Users/me/my app');
  });
}
