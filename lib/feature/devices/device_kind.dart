/// What a device probably is, guessed from its name and maker, so the list can show a fitting
/// picture and colour. A guess only: it never changes what the app does with the device.
enum DeviceKind {
  phone('Phone or tablet'),
  computer('Computer'),
  tv('TV or streamer'),
  console('Game console'),
  printer('Printer'),
  speaker('Speaker'),
  camera('Camera'),
  smartHome('Smart home'),
  network('Network device'),
  other('Device');

  const DeviceKind(this.label);
  final String label;

  // Checked in this order: the first kind with a matching word wins. "=word" must stand alone.
  static const _words = <(DeviceKind, List<String>)>[
    (DeviceKind.printer, ['printer', 'laserjet', 'deskjet', 'officejet', 'envy', 'epson', 'canon', 'brother', 'pixma']),
    (DeviceKind.console, ['ps4', 'ps5', 'playstation', 'xbox', 'nintendo', 'steamdeck', 'steam-deck']),
    (
      DeviceKind.tv,
      ['=tv', 'smarttv', 'androidtv', 'appletv', 'firetv', 'googletv', 'webos', 'bravia', 'roku', 'chromecast', 'firestick', 'fire-stick', 'aftmm', 'mibox', 'shield', 'tizen']
    ),
    (DeviceKind.speaker, ['echo', 'alexa', 'homepod', 'sonos', 'google-home', 'googlehome', 'nest-audio', 'nestaudio', 'speaker', 'soundbar']),
    (DeviceKind.camera, ['camera', 'ipcam', 'ezviz', 'hikvision', 'dahua', 'doorbell', 'imou', 'wyze', '-cam', 'cam-']),
    (
      DeviceKind.smartHome,
      ['esp-', 'esp32', 'esp8266', 'espressif', 'tuya', 'shelly', 'tasmota', 'sonoff', 'smartplug', 'smart-plug', 'bulb', 'wiz', 'philips-hue', 'meross', 'broadlink']
    ),
    (DeviceKind.network, ['openwrt', 'router', 'repeater', 'extender', 'access-point', 'mesh-node']),
    (
      DeviceKind.computer,
      ['desktop', 'laptop', 'macbook', 'imac', 'mac-mini', 'macmini', 'thinkpad', 'notebook', 'vivobook', 'zenbook', 'ideapad', '-pc', 'pc-', 'workstation', 'ubuntu', 'windows', 'surface']
    ),
    (
      DeviceKind.phone,
      ['iphone', 'ipad', 'android', 'galaxy', 'pixel', 'redmi', 'oneplus', 'oppo', 'vivo', 'realme', 'poco', 'phone', 'moto', 'nokia', 'huawei', 'honor', 'sm-', 'tablet']
    ),
  ];

  static DeviceKind guess(String name, String? maker) {
    final text = '$name ${maker ?? ''}'.toLowerCase();
    for (final (kind, words) in _words) {
      final hit = words.any((w) => w.startsWith('=')
          ? RegExp('(^|[^a-z])${w.substring(1)}(\$|[^a-z])').hasMatch(text)
          : text.contains(w));
      if (hit) return kind;
    }
    return DeviceKind.other;
  }
}
