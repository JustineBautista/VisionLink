import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// Must match the UUIDs in pi/visionlink_service.py exactly.
class VisionLinkProtocol {
  static final serviceUuid = Guid('b8a3e000-4c1d-4f3a-9a2b-5c6d7e8f9a01');
  static final commandUuid = Guid('b8a3e001-4c1d-4f3a-9a2b-5c6d7e8f9a01');
  static final statusUuid = Guid('b8a3e002-4c1d-4f3a-9a2b-5c6d7e8f9a01');
}
