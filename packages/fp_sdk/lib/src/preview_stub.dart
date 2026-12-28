import 'dart:convert';
import 'dart:typed_data';

Map<String, String> previewBytes(Uint8List bytes) => {
  'rgba': base64Encode(bytes),
};
