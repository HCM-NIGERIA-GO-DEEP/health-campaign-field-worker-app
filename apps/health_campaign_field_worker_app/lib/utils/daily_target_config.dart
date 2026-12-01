/// Daily target for the home progress bar, read from the REGISTRATION flow
/// config instead of the project record.
///
/// Config shape (top-level key of the flow config):
///
/// ```json
/// "dailyTarget": { "registrar": 35, "distributor": 35 }
/// ```
///
/// Import-free on purpose, so its tests compile on their own.
library;

/// Top-level key of the flow config that holds the per-role targets.
const String dailyTargetConfigKey = 'dailyTarget';

const String dailyTargetRegistrarKey = 'registrar';
const String dailyTargetDistributorKey = 'distributor';

/// Keys the registration flow is cached under in `app_config_schemas`, in the
/// order home.dart's navigateToFlowModule tries them.
const List<String> registrationSchemaKeys = ['REGISTRATIONFLOW', 'REGISTRATION'];

/// Mirrors the progress bar's count rule: a distributor (or combined user)
/// counts deliveries, everyone else counts households registered.
String dailyTargetRoleKey({required bool isDistributor}) =>
    isDistributor ? dailyTargetDistributorKey : dailyTargetRegistrarKey;

/// The registration flow config from the decoded `app_config_schemas` cache
/// (its `data` envelope), or null when no registration entry is cached.
dynamic registrationFlowFromSchemas(dynamic allSchemas) {
  if (allSchemas is! Map) return null;
  for (final key in registrationSchemaKeys) {
    final entry = allSchemas[key];
    if (entry is Map) return entry['data'];
  }
  return null;
}

/// The configured daily target for the role, or null when the config holds
/// no usable value (key missing, wrong shape, not a number, zero or
/// negative). Callers fall back to the project target on null. Never throws.
double? dailyTargetFromFlowConfig(
  dynamic flowConfig, {
  required bool isDistributor,
}) {
  if (flowConfig is! Map) return null;
  final targets = flowConfig[dailyTargetConfigKey];
  if (targets is! Map) return null;

  final raw = targets[dailyTargetRoleKey(isDistributor: isDistributor)];

  final double? value;
  if (raw is num) {
    value = raw.toDouble();
  } else if (raw is String) {
    value = double.tryParse(raw.trim());
  } else {
    value = null;
  }

  if (value == null || !value.isFinite || value <= 0) return null;
  return value;
}
