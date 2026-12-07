/// Apps whose screen contents are never sent to the AI provider.
///
/// Matching is done on the lower-cased Android package name.
class SensitiveApps {
  static const List<String> _keywords = [
    'bank',
    'paisa', // Google Pay India
    'phonepe',
    'paytm',
    'upi',
    'bhim',
    'razorpay',
    'cred.club',
    'zerodha',
    'groww',
    'paypal',
    'wallet',
    'authenticator',
    'authy',
    'bitwarden',
    'onepassword',
    '1password',
    'lastpass',
    'keepass',
    'dashlane',
    'keepersecurity',
    'passwordmanager',
    'metamask',
    'coinbase',
    'binance',
  ];

  static bool isSensitive(String? packageName) {
    if (packageName == null || packageName.isEmpty) return false;
    final pkg = packageName.toLowerCase();
    if (pkg == 'com.orailnoor.privateagent') return false;
    for (final k in _keywords) {
      if (pkg.contains(k)) return true;
    }
    return false;
  }
}
