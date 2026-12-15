import '../../../core/platform/contracts/device_source.dart';

/// One developer/system settings shortcut (DEV-02, DEV-13). [target] is opened when the OS can resolve
/// it; otherwise (or always, when null) the 2-4 [steps] are shown. DevFriend never toggles a setting.
class DevShortcut {
  const DevShortcut({required this.id, required this.title, required this.subtitle, required this.steps, this.target, this.statusKey});
  final String id;
  final String title;
  final String subtitle;
  final SettingsTarget? target;
  final List<String> steps;

  /// Snapshot field (section `developer`) holding the readable status, if any.
  final String? statusKey;
}

class DevShortcuts {
  DevShortcuts._();

  static const android = <DevShortcut>[
    DevShortcut(
      id: 'developer',
      title: 'Developer options',
      subtitle: 'Enable from About phone, then open',
      target: SettingsTarget.developer,
      statusKey: DeviceKeys.developerOptions,
      steps: [
        'Open Settings > About phone (on some devices: About phone > Software information).',
        'Tap "Build number" seven times and confirm with your screen lock.',
        'Go back to Settings > System > Developer options.',
      ],
    ),
    DevShortcut(
      id: 'usbDebugging',
      title: 'USB debugging',
      subtitle: 'Manual switch in Developer options',
      target: SettingsTarget.developer,
      statusKey: DeviceKeys.usbDebugging,
      steps: [
        'Enable Developer options (see the first shortcut).',
        'Open Settings > System > Developer options.',
        'Turn on "USB debugging", connect the computer and allow its RSA key when prompted.',
      ],
    ),
    DevShortcut(
      id: 'wirelessDebugging',
      title: 'Wireless debugging',
      subtitle: 'Pair an authorized computer over Wi-Fi',
      target: SettingsTarget.wirelessDebugging,
      statusKey: 'developer.wirelessAdb',
      steps: [
        'Connect the phone and the computer to the same Wi-Fi network.',
        'Open Settings > System > Developer options > Wireless debugging and turn it on.',
        'Tap "Pair device with pairing code" and run "adb pair <ip>:<port>" on the computer.',
        'Then run "adb connect <ip>:<port>" with the address shown on the phone.',
      ],
    ),
    DevShortcut(
      id: 'mockLocation',
      title: 'Mock location app',
      subtitle: 'Select DevFriend for Location Lab',
      target: SettingsTarget.developer,
      steps: [
        'Open Settings > System > Developer options.',
        'Scroll to "Select mock location app".',
        'Choose DevFriend.',
      ],
    ),
    DevShortcut(
      id: 'showTaps',
      title: 'Show taps / pointer location',
      subtitle: 'Visualize touches manually',
      target: SettingsTarget.developer,
      steps: [
        'Open Settings > System > Developer options.',
        'Under "Input", turn on "Show taps" or "Pointer location".',
      ],
    ),
    DevShortcut(
      id: 'animations',
      title: 'Animation scales',
      subtitle: 'Window, transition and animator speed',
      target: SettingsTarget.developer,
      statusKey: 'developer.animatorDurationScale',
      steps: [
        'Open Settings > System > Developer options.',
        'Under "Drawing", change "Window animation scale", "Transition animation scale" and "Animator duration scale".',
      ],
    ),
    DevShortcut(
      id: 'fontSize',
      title: 'Font size & display size',
      subtitle: 'Test text scaling',
      target: SettingsTarget.fontSize,
      steps: [
        'Open Settings > Display (on some devices: Display > Display size and text).',
        'Change "Font size" or "Display size".',
      ],
    ),
    DevShortcut(
      id: 'locale',
      title: 'Language & region',
      subtitle: 'Test localization',
      target: SettingsTarget.locale,
      steps: ['Open Settings > System > Languages.', 'Add or reorder system languages.'],
    ),
    DevShortcut(
      id: 'date',
      title: 'Date & time',
      subtitle: 'Time zone and automatic time',
      target: SettingsTarget.date,
      steps: ['Open Settings > System > Date & time.', 'Turn off "Set time automatically" to change the time or time zone.'],
    ),
    DevShortcut(
      id: 'systemUpdate',
      title: 'System updates',
      subtitle: 'Check for OS updates in Settings',
      target: SettingsTarget.systemUpdate,
      steps: [
        'Open Settings > System > Software update (or "System update").',
        'Tap "Check for update". DevFriend cannot see whether an update is available.',
      ],
    ),
    DevShortcut(
      id: 'about',
      title: 'About phone',
      subtitle: 'Model, Android version and build number',
      target: SettingsTarget.about,
      steps: ['Open the Settings app.', 'Scroll to the bottom and tap "About phone".'],
    ),
  ];

  static const ios = <DevShortcut>[
    DevShortcut(
      id: 'developerMode',
      title: 'Developer Mode',
      subtitle: 'Required to run development builds',
      steps: [
        'Connect the iPhone to a Mac with Xcode, or install a development build once.',
        'Open Settings > Privacy & Security > Developer Mode (it appears only after that).',
        'Turn on Developer Mode and restart when asked.',
      ],
    ),
    DevShortcut(
      id: 'xcodeConnection',
      title: 'Xcode device connection',
      subtitle: 'External developer tools required',
      steps: [
        'Connect the iPhone with a cable and tap "Trust" on the device.',
        'In Xcode open Window > Devices and Simulators.',
        'Enable "Connect via network" for wireless debugging.',
      ],
    ),
    DevShortcut(
      id: 'textSize',
      title: 'Text size',
      subtitle: 'Test Dynamic Type',
      steps: ['Open Settings > Display & Brightness > Text Size.', 'For larger sizes: Settings > Accessibility > Display & Text Size > Larger Text.'],
    ),
    DevShortcut(
      id: 'iosUpdate',
      title: 'Software update',
      subtitle: 'Check for iOS updates in Settings',
      steps: ['Open the Settings app and tap General.', 'Tap Software Update.'],
    ),
    DevShortcut(
      id: 'appSettings',
      title: 'DevFriend settings',
      subtitle: 'Permissions for this app',
      target: SettingsTarget.appDetails,
      steps: ['Open the Settings app.', 'Scroll down and tap DevFriend.'],
    ),
  ];

  /// Steps for opening any settings target when the OS cannot open it directly.
  static List<String> stepsFor(SettingsTarget t, {bool ios = false}) {
    if (ios) {
      return switch (t) {
        SettingsTarget.systemUpdate => const ['Open the Settings app and tap General.', 'Tap Software Update.'],
        SettingsTarget.battery => const ['Open the Settings app.', 'Tap Battery.'],
        SettingsTarget.storage => const ['Open the Settings app and tap General.', 'Tap iPhone Storage.'],
        SettingsTarget.wifi || SettingsTarget.network => const ['Open the Settings app.', 'Tap Wi-Fi (or Mobile Data).'],
        SettingsTarget.location => const ['Open the Settings app and tap Privacy & Security.', 'Tap Location Services.'],
        SettingsTarget.display || SettingsTarget.fontSize => const ['Open the Settings app.', 'Tap Display & Brightness (Text Size is there too).'],
        _ => const ['Open the Settings app.', 'Scroll down and tap DevFriend to review its permissions.'],
      };
    }
    for (final s in android) {
      if (s.target == t) return s.steps;
    }
    return switch (t) {
      SettingsTarget.battery => const ['Open the Settings app.', 'Tap Battery.'],
      SettingsTarget.storage => const ['Open the Settings app.', 'Tap Storage.'],
      SettingsTarget.wifi => const ['Open the Settings app and tap Network & internet.', 'Tap Internet (or Wi-Fi).'],
      SettingsTarget.network => const ['Open the Settings app.', 'Tap Network & internet (or Connections).'],
      SettingsTarget.location => const ['Open Settings > Location.', 'Turn on "Use location".'],
      SettingsTarget.display => const ['Open the Settings app.', 'Tap Display.'],
      SettingsTarget.accessibility => const ['Open the Settings app.', 'Tap Accessibility.'],
      SettingsTarget.appDetails => const ['Open Settings > Apps.', 'Choose the app to see its info and permissions.'],
      _ => const ['Open the Settings app.', 'Use the search field at the top to find the setting.'],
    };
  }
}
