// Keep the service tier separate from reasoning effort. Only the bundled CLI
// catalog (not a site's /models payload) supplies these capabilities.
bool offersFast(Map row) {
  final tiers = row['serviceTiers'] ?? row['service_tiers'];
  if (tiers is List && tiers.isNotEmpty) {
    return tiers.whereType<Map>().any((tier) => tier['id'] == 'priority');
  }
  final legacy = row['additionalSpeedTiers'] ?? row['additional_speed_tiers'];
  return legacy is List && legacy.contains('fast');
}

const fastRejected =
    '服务商不接受当前快速模式。请在 MuxWing 编辑此 API 配置，关闭「快速模式」并保存，重开对应窗口后手动重试。';

// A generic 400, exhausted balance or unrelated model failure says nothing
// about support for priority. Never echo remote error text to the user.
bool rejectsFast(Object? value) {
  if (value is Map) {
    final error = value['error'] ?? value;
    if (error is! Map) return false;
    if (error['param'] == 'service_tier' &&
        const {
          'unsupported_parameter',
          'unsupported_value',
          'invalid_value',
          'invalid_parameter',
          'unknown_parameter',
        }.contains(error['code'])) {
      return true;
    }
    value = error['message'];
  }
  if (value is! String) return false;
  final text = value.toLowerCase();
  return (text.contains('service_tier') || text.contains('service tier')) &&
      RegExp(
        r'unsupported|not supported|does not support|not available|not allowed|'
        r'unknown parameter|unrecognized|invalid value|不支持|不允许|不可用',
      ).hasMatch(text);
}
