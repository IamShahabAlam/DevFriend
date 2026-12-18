/// Capability/permission status vocabulary (spec §2). Use these exact states in UI; never show
/// "Running" without confirmation from the native engine.
enum CapabilityStatus {
  available('Available'),
  setupRequired('Setup required'),
  running('Running'),
  limited('Limited'),
  notSupported('Not supported'),
  interrupted('Interrupted');

  const CapabilityStatus(this.label);
  final String label;
}

/// Result of a runtime capability check, with an actionable reason when not available.
/// Immutable: every field is final and the constructor is const.
class Capability {
  const Capability(this.status, {this.reason, this.action});

  final CapabilityStatus status;
  final String? reason; // why it is limited/unsupported/needs setup
  final String? action; // e.g. "Open developer options"

  bool get usable => status == CapabilityStatus.available || status == CapabilityStatus.running || status == CapabilityStatus.limited;

  static const available = Capability(CapabilityStatus.available);

  factory Capability.fromMap(Map<dynamic, dynamic> m) => Capability(
        CapabilityStatus.values.firstWhere((s) => s.name == m['status'], orElse: () => CapabilityStatus.notSupported),
        reason: m['reason'] as String?,
        action: m['action'] as String?,
      );
}

/// Uniform result for platform calls: success value or a typed, user-presentable error.
sealed class Result<T> {
  const Result();
}

class Ok<T> extends Result<T> {
  const Ok(this.value);
  final T value;
}

class Err<T> extends Result<T> {
  const Err(this.message, {this.code, this.details});
  final String message; // concise, user-facing
  final String? code; // stable machine code, e.g. PERMISSION_DENIED
  final String? details; // optional redacted technical details
}
